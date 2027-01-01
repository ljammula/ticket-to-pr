#!/usr/bin/env bash
# What each agent is told, live: claude, codex, copilot, opencode and pi, at the versions in
# local/Dockerfile, each in the runner's box behind the network lock, talking to a stand-in for its
# model (tests/agents-live.py): no sign-in, no tokens spent. Needs docker and the image. Run it after a
# change to local/agents/, local/lib/skills.py or the versions in local/Dockerfile; agents.yml does on a PR.
#   bash tests/agents-live.sh            (TP_UPSTREAM_PROXY=host:port behind a corporate proxy)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The docker VM shares this folder with the boxes, not /var/folders.
mkdir -p "$HOME/.cache/ticket-to-pr"; TMP="$(mktemp -d "$HOME/.cache/ticket-to-pr/test.XXXXXX")"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg" TP_BOX_WAIT=off
git config --global user.name test; git config --global user.email test@example.com
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }

stamp="agents-$$" run="$TMP/run"; mkdir -p "$run/seen"
trap 'set -- $?; docker rm -f "tp-relay-$stamp" >/dev/null 2>&1; egress_down "$run" "$stamp"; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
EGRESS=on BOX_CACHE="" AGENT_TIMEOUT=120
net="$(egress_up "$run" "$stamp")" || { echo "the egress proxy did not start"; exit 1; }
egress_env
# The stand-in has the login relay's name and port: claude and codex reach it by the wiring of a real run.
docker run -d --rm --name "tp-relay-$stamp" --network "$net" --network-alias tp-relay --user "$(id -u):$(id -g)" --cap-drop ALL \
  -v "$ROOT/tests/agents-live.py:/opt/model.py:ro" -v "$run/seen:/seen" "$IMAGE" python3 /opt/model.py /seen >/dev/null \
  || { echo "the stand-in model did not start"; exit 1; }
for _ in $(seq 1 50); do docker logs "tp-relay-$stamp" 2>&1 | grep listening >/dev/null && break; sleep 0.2; done

# The repos: a skill in .agents/skills, one still in .claude/skills, .claude/skills as a link, a copy in both, and two
# that one agent or another does not list: no name, and a colon in the description.
DESC="Use for a change to the tide tables"
skill_repo() {  # skill_repo <dir> <folder of the skill>
  git init -q "$1"; mkdir -p "$1/$2/tides"
  printf -- '---\nname: tides\ndescription: %s\n---\nRead doc/tides.md first.\n' "$DESC" > "$1/$2/tides/SKILL.md"
}
skill_repo "$TMP/agents" .agents/skills
skill_repo "$TMP/claude" .claude/skills
skill_repo "$TMP/link" .agents/skills; mkdir "$TMP/link/.claude"; ln -s ../.agents/skills "$TMP/link/.claude/skills"
skill_repo "$TMP/both" .agents/skills; skill_repo "$TMP/both" .claude/skills
skill_repo "$TMP/noname" .agents/skills; printf -- '---\ndescription: %s\n---\nx\n' "$DESC" > "$TMP/noname/.agents/skills/tides/SKILL.md"
skill_repo "$TMP/colon" .agents/skills; printf -- '---\nname: tides\ndescription: Tides: %s\n---\nx\n' "$DESC" > "$TMP/colon/.agents/skills/tides/SKILL.md"
REPOS="agents claude link both noname colon"
for r in $REPOS; do git -C "$TMP/$r" add -A; git -C "$TMP/$r" commit -qm base; done

# agent_run <agent> <repo>: one session as run.sh starts it (its adapter, the build prompt, the skill list),
# with a made-up sign-in and the stand-in's address.
agent_run() (
  local agent="$1" id="$2-$1" env_args=() v skills
  local work="$TMP/w-$id" home="$TMP/h-$id"
  git clone -q "$TMP/$2" "$work"; mkdir -p "$home" "$TMP/m-$id/.codex"
  printf '{"auth_mode":"apikey","OPENAI_API_KEY":"made-up"}\n' > "$TMP/m-$id/.codex/auth.json"
  RELAY_ADDR="http://tp-relay:3129/$id"
  export HOME="$TMP/m-$id" CLAUDE_CODE_OAUTH_TOKEN=made-up COPILOT_GITHUB_TOKEN=github_pat_madeup TP_MODEL=""
  case "$agent" in
    opencode|pi) export TP_LOCAL_MODEL_URL="$RELAY_ADDR/v1" TP_MODEL=stand-in ;;
    codex) TP_MODEL=gpt-5.5 ;;
    copilot) TP_MODEL=gpt-5.5; env_args=(-e COPILOT_OFFLINE=true -e "COPILOT_PROVIDER_BASE_URL=$RELAY_ADDR/v1" -e COPILOT_PROVIDER_API_KEY=made-up) ;;
  esac
  load_agent "$agent"; agent_prepare "$home" "$run"
  ! relay_on || [ -z "${AGENT_RELAY[2]}" ] || env_args+=(-e "${AGENT_RELAY[2]}=$RELAY_ADDR")
  ! relay_on || env_args+=(-e "${AGENT_RELAY[1]}=made-up")
  for v in ${AGENT_ENV[@]+"${AGENT_ENV[@]}"}; do env_args+=(-e "$v"); done
  [ "$(id -u)" != 0 ] || env_args+=(-e IS_SANDBOX=1)   # Claude Code refuses to run unattended as root outside a sandbox
  python3 "$HERE/lib/skills.py" "$work" HEAD "$agent" > "$TMP/$id.skills"; IFS= read -r -d '' skills < "$TMP/$id.skills"
  agent_command "$(agent_prompt backlog/T-1.md)$skills"
  box "tp-agent-$stamp-$id" "$work" "$home" "$net" 120 "${EGRESS_ENV[@]}" ${env_args[@]+"${env_args[@]}"} -- "${AGENT_CMD[@]}" > "$TMP/$id.log" 2>&1 < /dev/null
  echo $? > "$TMP/$id.exit"
)

AGENTS="claude codex copilot opencode pi"
for r in $REPOS; do
  for a in $AGENTS; do agent_run "$a" "$r" & done; wait
done

# told <run>: how many times the model was given the skill's description, in the call that holds the ticket.
told() {
  python3 - "$run/seen/$1" "$DESC" <<'PY'
import glob, sys
calls = [open(f, encoding="utf-8").read() for f in glob.glob(sys.argv[1] + "/*.json")]
calls = [c for c in calls if "backlog/T-1.md" in c and '"tools"' in c]
print(calls[0].count(sys.argv[2]) if calls else "no call")
PY
}
for a in $AGENTS; do
  for r in $REPOS; do
    check "$a: is told of the repo's skill once, by name and description ($r)" "$(cat "$TMP/$r-$a.exit" 2>/dev/null):$(told "$r-$a")" "0:1"
    check "$a:   and the session leaves no file behind" "$(git -C "$TMP/w-$r-$a" status --porcelain --ignored)" ""
  done
done

echo "$fails failed"
TP_END=1
[ "$fails" = 0 ]
