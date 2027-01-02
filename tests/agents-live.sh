#!/usr/bin/env bash
# What each agent is told, live: claude, codex, copilot, opencode and pi, at the versions in
# local/Dockerfile, each in the runner's box behind the network lock, talking to a stand-in for its
# model (tests/agents-live.py): no sign-in, no tokens spent. Needs docker and the image. Run it after a
# change to local/agents/, local/hook/, local/lib/skills.py or the versions in local/Dockerfile; agents.yml does on a PR.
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

# A repo with a check of its own, an old problem in the base, for the edit check (TP_EDIT_CHECK).
git init -q "$TMP/edit"; mkdir "$TMP/edit/scripts"; echo 'bad old' > "$TMP/edit/old.txt"
cat > "$TMP/edit/scripts/check-repo.sh" <<'CHECK'
#!/usr/bin/env bash
cd "$(dirname "$0")/.." || exit 1
! git grep -n 'bad' -- '*.txt' | sed -E 's/^([^:]*:[0-9]+:).*/\1 WRITE-GOOD here/' | grep .
CHECK
chmod +x "$TMP/edit/scripts/check-repo.sh"
git -C "$TMP/edit" add -A; git -C "$TMP/edit" commit -qm base

# agent_run <agent> <repo> [session]: one session as run.sh starts it (its adapter, the build prompt, the skill list,
# the edit check when EDIT_CHECK is on), with a made-up sign-in and the stand-in's address.
agent_run() (
  # shellcheck disable=SC2034  # EDIT_HOOK: read by agent_command
  local agent="$1" id="$2${3:+-$3}-$1" env_args=() v skills base kit="" pdir="" EDIT_HOOK="" REFUSE_HOOK="" run="$TMP/r-$2${3:+-$3}-$1"
  local work="$TMP/w-$id" home="$TMP/h-$id"
  git clone -q "$TMP/$2" "$work"; base="$(git -C "$work" rev-parse HEAD)"; mkdir -p "$run" "$home" "$TMP/m-$id/.codex"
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
  edit_ready; hook_session "${3:-agent}-1"
  # The explorer as the runner calls it (TP_EXPLORE), the stand-in in the login relay's place; then, as "note", a builder
  # with what it left.
  if [ "${3:-}" = explore ]; then
    # shellcheck disable=SC2034  # read by agent_command; hook_session set it, which ticket_explore is never under
    REFUSE_HOOK=""
    relay_up() { RELAY_ENV=("${env_args_of[@]}"); }; relay_down() { :; }; egress_allow() { :; }
    svc() { :; }   # no services in these repos
    local env_args_of=("${env_args[@]}") rel=.ticket.md ticket="$TMP/T-1.md" REVISE=0 pdir="" AGENT_OUTSIDE=0 SECRETS=() EXPLORE=on
    stamp="$stamp-$id"; ticket_explore 2> "$TMP/$id.log"; return
  elif [ "${3:-}" = note ]; then cp "$TMP/r-edit-explore-$1/explore.md" "$run/" 2>/dev/null; explore_back; fi
  agent_command "$(agent_prompt backlog/T-1.md)$(explore_build_prompt)$skills"
  box "tp-agent-$stamp-$id" "$work" "$home" "$net" 120 "${EGRESS_ENV[@]}" ${env_args[@]+"${env_args[@]}"} ${HOOK_ARGS[@]+"${HOOK_ARGS[@]}"} -- "${AGENT_CMD[@]}" > "$TMP/$id.log" 2>&1 < /dev/null
  echo $? > "$TMP/$id.exit"
  edit_take "$home"
)

AGENTS="claude codex copilot opencode pi"
# all <repo> [session]: every agent at once, in the background; two of these run side by side (a box takes up to a core).
all() { local a; for a in $AGENTS; do agent_run "$a" "$@" & done; }
all agents; all claude; wait
all link; all both; wait
all noname; all colon; wait
EDIT_CHECK=on; all edit agent; all edit plan; wait
EDIT_CHECK=off; all edit off; all edit refuse; wait
all edit path; wait
mkdir "$TMP/edit/doc"; echo tides > "$TMP/edit/doc/tides.md"; git -C "$TMP/edit" add -A; git -C "$TMP/edit" commit -qm doc; echo 'id: T-1' > "$TMP/T-1.md"
all edit explore; wait
all edit note; wait

# heard <run>: each problem of the edit check in the run's last call to the model, in order, and after which step.
heard() {
  python3 - "$run/seen/$1" <<'PY'
import glob, json, re, sys
calls = [json.load(open(f, encoding="utf-8")) for f in sorted(glob.glob(sys.argv[1] + "/*.json"))]
calls = [c for c in calls if c.get("tools")]
seen, step = [], 0
marks = ('"type": "tool_result"', '"role": "tool"', '"type": "function_call_output"', '"type": "custom_tool_call_output"')
for item in (calls[-1].get("messages") or calls[-1].get("input")) if calls else []:
    text = json.dumps(item)
    step += sum(text.count(m) for m in marks)
    seen += [f"{step}:{f}" for f in re.findall(r"(?:\\n)?([a-z]+\.txt:\d+): WRITE-GOOD", text)]
print(f"{step} steps", *seen)
PY
}
for a in $AGENTS; do
  check "$a: edit check on: each new problem once, after the edit or command that made it, none of the base's" \
    "$(cat "$TMP/edit-agent-$a.exit"):$(heard "edit-agent-$a")" "0:4 steps 1:bad.txt:1 3:worse.txt:1"
  check "$a:   it ran after the three changes, not after the read" "$(cut -f1,2,4 "$TMP/r-edit-agent-$a/edit-check.tsv" | paste -sd, - | tr '\t' ' ')" "agent-1 ran 1,agent-1 ran 1,agent-1 ran 0"
  check "$a:   a planning session has no hook" "$(heard "edit-plan-$a"):$(ls "$TMP/h-edit-plan-$a/.tp-edit-check" 2>/dev/null)" "4 steps:"
  check "$a:   off: no hook" "$(heard "edit-off-$a"):$(ls -d "$TMP/h-edit-off-$a/.tp-edit-check" 2>/dev/null)" "4 steps:"
done

# refused <run>: after which steps the model was told that one was refused, in its last call.
refused() {
  python3 - "$run/seen/$1" <<'PY'
import glob, json, re, sys
calls = [json.load(open(f, encoding="utf-8")) for f in sorted(glob.glob(sys.argv[1] + "/*.json"))]
calls = [c for c in calls if c.get("tools")]
said, step = [], 0
marks = ('"type": "tool_result"', '"role": "tool"', '"type": "function_call_output"', '"type": "custom_tool_call_output"')
for item in (calls[-1].get("messages") or calls[-1].get("input")) if calls else []:
    text = json.dumps(item)
    step += sum(text.count(m) for m in marks)
    said += [f"{step}:{w}" for w in re.findall(r"Refused before it ran: (Makefile|this throws away)", text)]
print(f"{step} steps", *said)
PY
}
for a in $AGENTS; do
  check "$a: a protected file and a harmful command are refused, and it hears why" "$(cat "$TMP/edit-refuse-$a.exit"):$(refused "edit-refuse-$a")" "0:4 steps 1:Makefile 2:this throws away 3:Makefile"
  check "$a:   nothing of them happened, and the step after did" "$(git -C "$TMP/w-edit-refuse-$a" status --porcelain)" "?? fine.txt"
  check "$a:   and the run counts them" "$(run="$TMP" home="$TMP/h-edit-refuse-$a"; refused_row | cut -f2)" 3
done

case " $AGENTS " in *" opencode "*)
  check "opencode: fetches no package at its start, which the edit check would wait for" \
    "$(grep -c "dependency install" "$TMP/h-edit-agent-opencode/.local/share/opencode/log/opencode.log")" 0 ;;
esac

# given <run> <text>: how many times the last call to the model holds the text.
given() { local f; f="$(find "$run/seen/$1" -name '*.json' | sort | tail -1)"; grep -oF -- "$2" "$f" | wc -l | tr -d ' '; }
for a in $AGENTS; do check "$a: its commands find the image's Go" "$(given "edit-path-$a" /usr/local/go/bin/go)" 1; done
for a in $AGENTS; do
  check "$a: the explorer is asked to explore, and what holds of its note is kept" "$(given "edit-explore-$a" 'You only explore')|$(cat "$TMP/r-edit-explore-$a/explore.md")" "1|doc/tides.md: explains the tide tables"
  check "$a:   the builder is told of the note and reads it" "$(given "edit-note-$a" 'They are hints, not part of the ticket'),$(given "edit-note-$a" 'explains the tide tables')" "1,1"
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
