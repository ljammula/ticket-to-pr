#!/usr/bin/env bash
# Work markdown tickets on this Mac, one at a time, and open a PR for each that passes the gate.
#
#   local/run.sh [--agent claude|codex] [--no-pr] [--rebuild] <repo-dir> <ticket.md>...
#   local/run.sh --gate-only <repo-dir>    run the repo's scripts/check.sh in the box, as tickets do
#                                          (working tree as it is, compose services up); for installs
#
# For each ticket:
#   1. a fresh clone of <repo-dir> at its default branch (origin's, after a fetch)
#   2. the agent works it in a container that sees only that clone: no keys, no home folder,
#      no host environment, no docker socket, and not the clone's .git (a scratch one stands in)
#   3. guard: no protected path changed, no test deleted or skipped
#   4. the gate, scripts/check.sh, in the same kind of container, still with no keys;
#      on a failure the agent gets the log and one more try
#   5. push a branch and open a PR (on this Mac, with your git and gh sign-in)
# Tests that need keys never run here: run local/live.sh on a PR after you have read its diff.
#
# Agent sign-in: claude reads CLAUDE_CODE_OAUTH_TOKEN from the environment or the keychain
# (security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w); codex uses a copy
# of ~/.codex/auth.json. That sign-in is the only credential inside the agent's container.
# Optional per repo: .ticket-to-pr/compose.yml, started for the agent and the gate (no keys).
set -euo pipefail

TP_HOME="${TP_HOME:-$HOME/.cache/ticket-to-pr}"
IMAGE="${TP_IMAGE:-ticket-to-pr-agent:1}"
AGENT_TIMEOUT="${TP_AGENT_TIMEOUT:-3600}"   # seconds per agent attempt
GATE_TIMEOUT="${TP_GATE_TIMEOUT:-1800}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Paths the agent may not change. Same list as the Actions workflow, plus the local runner's
# config and the lint and type settings of Python and Node repos.
PROTECTED='^(\.github/|\.claude/|\.ticket-to-pr/|scripts/|backlog/|AGENTS\.md$|CLAUDE\.md$|docs/engineering-standards\.md$|docs/design-guide/|Makefile$)|(^|/)(\.golangci\.yml|\.?ruff\.toml|mypy\.ini|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'
TEST_FILE='(_test\.go|(^|/)test_[^/]*\.py|_test\.py|\.(test|spec)\.[cm]?[jt]sx?)$'
SKIP_ADDED='\bt\.Skip|pytest\.mark\.skip|unittest\.skip|\b(it|test|describe)\.(skip|only)\(|\bx(it|describe)\('

say() { printf '%s\n' "$*" >&2; }
die() { say "error: $*"; exit 1; }

need_docker() {
  # Prefer the runner's own colima VM (colima start ticket-to-pr), which shares $HOME.
  if [ -z "${DOCKER_HOST:-}" ] && [ -S "$HOME/.colima/ticket-to-pr/docker.sock" ]; then
    export DOCKER_HOST="unix://$HOME/.colima/ticket-to-pr/docker.sock"
  fi
  docker info >/dev/null 2>&1 && return 0
  die "docker is not reachable. Start it (colima start) or set DOCKER_HOST, e.g. DOCKER_HOST=unix://\$HOME/.colima/<profile>/docker.sock"
}

ensure_image() {
  if [ "${1:-0}" = 1 ] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    say "building $IMAGE (first run takes a few minutes)"
    docker build -q -t "$IMAGE" "$HERE" >/dev/null
  fi
  docker volume create tp-cache >/dev/null
  docker run --rm --user 0 -v tp-cache:/cache "$IMAGE" chown "$(id -u):$(id -g)" /cache
  # Docker mounts an empty folder when the VM does not share a path: check that it does.
  mkdir -p "$TP_HOME"; local mark; mark="$(mktemp "$TP_HOME/.mount-check.XXXXXX")"
  docker run --rm -v "$TP_HOME:/tp" "$IMAGE" test -f "/tp/$(basename "$mark")" || {
    rm -f "$mark"; die "the docker VM does not share $TP_HOME with containers (colima shares \$HOME by default; check the profile's mounts)"; }
  rm -f "$mark"
}

# box <name> <workdir> <home> <network> <timeout> [docker args...] -- <command...>
# A container that sees only <workdir> at /work and <home>. The clone's own .git is masked by a
# throwaway copy taken at the base commit, so nothing the box does to git reaches this Mac's git.
box() {
  local name="$1" work="$2" home="$3" net="$4" limit="$5"; shift 5
  local scratch="$home.git"
  rm -rf "$scratch"; cp -R "$work/.git" "$scratch"
  local extra=()
  while [ "$1" != -- ]; do extra+=("$1"); shift; done; shift
  local status=0
  docker run --rm --name "$name" --init \
    --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges \
    --network "$net" --memory 6g --pids-limit 2048 \
    -v "$work:/work" -v "$scratch:/work/.git" \
    -v "$home:/home/agent" -e HOME=/home/agent -e USER=agent \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
    -v tp-cache:/cache \
    ${extra[@]+"${extra[@]}"} \
    "$IMAGE" timeout --kill-after=30 "$limit" "$@" || status=$?
  rm -rf "$scratch"
  return $status
}

agent_prompt() {  # agent_prompt <ticket path in /work> [gate log]
  local p="Work the ticket in $1. Follow AGENTS.md and the engineering standards it names. Read and follow .claude/skills/tdd/SKILL.md for each acceptance criterion, then .claude/skills/before-done/SKILL.md before you finish. Do not run git add, git commit or git push. Never edit the protected paths listed in AGENTS.md. Run ./scripts/check.sh before you finish. You have no API keys or secrets here, by design: mock external services in unit tests, and do not try to find keys. When done, write your summary to .ticket-summary.md in the repository root."
  if [ -n "${2:-}" ]; then
    p="$p The gate (./scripts/check.sh) failed after your first attempt. The end of its log is in .ticket-gate.log. Fix the cause, run ./scripts/check.sh until it passes, and update .ticket-summary.md."
  fi
  printf '%s' "$p"
}

run_agent() {  # run_agent <agent> <work> <home> <net> <name> <prompt> <log>
  local agent="$1" work="$2" home="$3" net="$4" name="$5" prompt="$6" log="$7"
  if [ "$agent" = claude ]; then
    jq -n '{projects: {"/work": {hasTrustDialogAccepted: true}}}' > "$home/.claude.json"
    box "$name" "$work" "$home" "$net" "$AGENT_TIMEOUT" -e CLAUDE_CODE_OAUTH_TOKEN -- \
      claude -p "$prompt" --max-turns 150 --permission-mode bypassPermissions \
        --disallowedTools "Bash(git commit:*)" "Bash(git push:*)" "Bash(gh:*)" > "$log" 2>&1
  else
    box "$name" "$work" "$home" "$net" "$AGENT_TIMEOUT" -- \
      codex exec --dangerously-bypass-approvals-and-sandbox "$prompt" > "$log" 2>&1
  fi
}

guard() {  # guard <work> <base>: stage the change and refuse protected paths, deleted or skipped tests
  local work="$1" base="$2" changed bad
  git -C "$work" add -A
  changed="$(git -C "$work" diff --cached --name-only "$base")"
  [ -n "$changed" ] || { say "the agent made no change"; return 1; }
  bad="$(printf '%s\n' "$changed" | grep -E "$PROTECTED" || true)"
  [ -z "$bad" ] || { say "the agent changed protected paths: $bad"; return 1; }
  bad="$(git -C "$work" diff --cached --name-only --diff-filter=D "$base" | grep -E "$TEST_FILE" || true)"
  [ -z "$bad" ] || { say "the agent deleted tests: $bad"; return 1; }
  local added; added="$(git -C "$work" diff --cached -U0 "$base" | grep -E '^\+' || true)"
  if grep -qE "$SKIP_ADDED" <<<"$added"; then
    say "the agent added a skipped or focused test"; return 1
  fi
}

keychain() { security find-generic-password -s ticket-to-pr -a "$1" -w 2>/dev/null; }

field() { sed -n "s/^$1:[[:space:]]*//p" "$2" | head -1 | tr -d '\r'; }

work_ticket() {  # work_ticket <agent> <repo> <ticket> <open_pr>
  local agent="$1" repo="$2" ticket="$3" open_pr="$4"
  local slug stamp run work home base branch tid title url net="bridge" proj="" status=0
  slug="$(basename "$ticket" .md | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | sed 's/-*$//')"
  stamp="$(date +%Y%m%d-%H%M%S)"
  run="$TP_HOME/runs/$stamp-$slug"; work="$run/work"; home="$run/home"
  mkdir -p "$home"; chmod 700 "$run"
  say "== $ticket ($agent) -> $run"
  local t0; t0=$(date +%s)

  # 1. fresh clone at the default branch
  local origin default
  origin="$(git -C "$repo" remote get-url origin 2>/dev/null || true)"
  if [ -n "$origin" ]; then
    git -C "$repo" fetch -q origin
    default="$(git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
    default="${default:-main}"
    base="$(git -C "$repo" rev-parse "origin/$default")"
  else
    default="$(git -C "$repo" symbolic-ref --short HEAD)"; base="$(git -C "$repo" rev-parse HEAD)"
  fi
  git clone -q --no-hardlinks "$repo" "$work"
  [ -z "$origin" ] || git -C "$work" fetch -q "$repo" "+refs/remotes/origin/*:refs/remotes/origin/*"
  git -C "$work" checkout -q --detach "$base"
  [ -z "$origin" ] || git -C "$work" remote set-url origin "$origin"

  # The ticket: the committed backlog file if it is one, else a copy the change leaves out.
  local in_repo="" rel
  case "$ticket" in /*) ;; *) ticket="$PWD/$ticket" ;; esac
  rel="${ticket#"$(cd "$repo" && pwd)"/}"
  if [ "$rel" != "$ticket" ] && git -C "$work" cat-file -e "$base:$rel" 2>/dev/null; then
    in_repo="$rel"
    grep -qE '^status:[[:space:]]*ready([[:space:]]|$)' "$work/$rel" || { say "$rel is not status: ready"; return 1; }
  else
    cp "$ticket" "$work/.ticket.md"; rel=".ticket.md"
  fi
  tid="$(field id "$ticket" | tr -cd '[:alnum:]-')"; tid="${tid:-$(basename "$ticket" .md)}"
  title="$(field title "$ticket")"; title="${title:-$(basename "$ticket" .md)}"
  branch="ticket/$slug-$agent-$stamp"

  # Local dependencies from the default branch's compose file (never the agent's copy).
  if [ -f "$work/.ticket-to-pr/compose.yml" ]; then
    proj="tp-$(printf '%s' "$stamp-$slug" | tr -c 'a-z0-9' '-' | cut -c1-40)"
    cp "$work/.ticket-to-pr/compose.yml" "$run/compose.yml"
    docker compose -p "$proj" -f "$run/compose.yml" up -d --wait >/dev/null
    net="${proj}_default"
  fi

  # Agent sign-in, the only credential the agent's container gets.
  if [ "$agent" = claude ]; then
    : "${CLAUDE_CODE_OAUTH_TOKEN:=$(keychain CLAUDE_CODE_OAUTH_TOKEN || true)}"
    [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || die "no Claude token: run claude setup-token, then security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w"
    export CLAUDE_CODE_OAUTH_TOKEN
  else
    [ -f "$HOME/.codex/auth.json" ] || die "no ~/.codex/auth.json: run codex login"
    mkdir -p "$home/.codex"; ( umask 077; cp "$HOME/.codex/auth.json" "$home/.codex/auth.json"; cp "$HOME/.codex/auth.json" "$run/.auth.orig" )
  fi

  local attempt gate_ok=0 why="" tree=""
  for attempt in 1 2; do
    local log_tail=""
    [ "$attempt" = 1 ] || { tail -150 "$run/gate.log" > "$work/.ticket-gate.log"; log_tail=1; }
    run_agent "$agent" "$work" "$home" "$net" "tp-agent-$stamp" "$(agent_prompt "$rel" "$log_tail")" "$run/agent-$attempt.log" \
      || say "agent exited non-zero (attempt $attempt); see $run/agent-$attempt.log"
    rm -f "$work/.ticket-gate.log"
    [ -f "$work/.ticket-summary.md" ] && cp "$work/.ticket-summary.md" "$run/summary.md"
    mv "$work/.ticket-summary.md" "$run/.summary.tmp" 2>/dev/null || true
    [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
    if ! guard "$work" "$base"; then why="guard"; break; fi
    tree="$(git -C "$work" write-tree)"   # the guarded change: exactly this is committed
    git -C "$work" reset -q
    mkdir -p "$run/gate-home"
    if box "tp-gate-$stamp" "$work" "$run/gate-home" "$net" "$GATE_TIMEOUT" -e LINT_BASE=HEAD -- \
         ./scripts/check.sh > "$run/gate.log" 2>&1; then
      gate_ok=1; break
    fi
    why="gate"; say "gate failed (attempt $attempt); log $run/gate.log"
    [ "$rel" != .ticket.md ] || mv "$run/.ticket.tmp" "$work/.ticket.md"
    mv "$run/.summary.tmp" "$work/.ticket-summary.md" 2>/dev/null || true
  done

  # Hand the agent's sign-in back: a refresh inside the box would otherwise log this Mac out.
  # Only when the box refreshed it, so a newer sign-in on this Mac is never overwritten.
  if [ "$agent" = codex ] && ! cmp -s "$home/.codex/auth.json" "$run/.auth.orig"; then
    ( umask 077; cp "$home/.codex/auth.json" "$HOME/.codex/auth.json.tp-new" ) && mv "$HOME/.codex/auth.json.tp-new" "$HOME/.codex/auth.json"
  fi
  rm -rf "$home/.codex" "$home/.claude.json" "$run/.auth.orig"
  [ -z "$proj" ] || docker compose -p "$proj" -f "$run/compose.yml" down -v >/dev/null 2>&1 || true

  local mins=$(( ($(date +%s) - t0 + 59) / 60 ))
  if [ "$gate_ok" != 1 ]; then
    say "NOT DONE $tid after ${mins} min: $why failed. Work kept in $run"
    return 1
  fi

  # 5. commit, push, PR: runs no code from the change (hooks off, host git config only).
  # Commit the tree the guard passed, not whatever the gate left behind (lockfiles, caches).
  git -C "$work" read-tree "$tree"
  if [ -n "$in_repo" ]; then
    git -C "$work" show "$base:$in_repo" | sed -E 's/^status:[[:space:]]*ready/status: in-review/' > "$run/ticket.md"
    git -C "$work" update-index --add --cacheinfo "100644,$(git -C "$work" hash-object -w "$run/ticket.md"),$in_repo"
  fi
  git -C "$work" -c core.hooksPath=/dev/null commit -q --no-verify -m "$tid: $title"
  git -C "$work" checkout -q -- . 2>/dev/null || true
  {
    if [ -n "$in_repo" ]; then echo "Ticket: \`$in_repo\` · agent: $agent"
    else echo "Ticket (not in the repo) · agent: $agent"; echo; echo '<details><summary>Ticket</summary>'; echo; cat "$ticket"; echo; echo '</details>'; fi
    echo
    if [ -s "$run/summary.md" ]; then cat "$run/summary.md"; else echo "_The agent wrote no summary._"; fi
    echo; echo "---"
    echo "Gate \`scripts/check.sh\` passed locally before this PR opened (attempt $attempt, ${mins} min, no secrets)."
    echo "Tests that need keys have not run: after review, \`local/live.sh <repo> <PR>\`."
    echo; echo '<details><summary>Gate log (end)</summary>'; echo; echo '```'; tail -40 "$run/gate.log"; echo '```'; echo '</details>'
  } > "$run/body.md"
  if [ "$open_pr" != 1 ]; then
    say "DONE $tid in ${mins} min (no PR: --no-pr). Commit in $work, body $run/body.md"
    return 0
  fi
  git -C "$work" -c core.hooksPath=/dev/null push -q origin "HEAD:refs/heads/$branch" 2>"$run/push.log" \
    || { cat "$run/push.log" >&2; say "NOT DONE $tid: push failed. Commit kept in $work"; return 1; }
  url="$(cd "$work" && gh pr create --base "$default" --head "$branch" --title "$tid: $title" --body-file "$run/body.md" 2>"$run/pr.log")" \
    || { cat "$run/pr.log" >&2; say "NOT DONE $tid: gh pr create failed (branch $branch is pushed)"; return 1; }
  say "DONE $tid in ${mins} min: $url"
  echo "$url"
}

# Run the gate on a repo's working tree exactly as a ticket's gate runs: in a box with no keys,
# with the services from .ticket-to-pr/compose.yml. Used when installing the kit.
gate_only() {  # gate_only <repo>
  local repo="$1" stamp run net="bridge" proj="" status=0
  stamp="$(date +%Y%m%d-%H%M%S)"; run="$TP_HOME/runs/$stamp-gate-only"
  mkdir -p "$run/home"
  rsync -a --exclude .venv --exclude node_modules "$repo/" "$run/work/"
  if [ -f "$run/work/.ticket-to-pr/compose.yml" ]; then
    proj="tp-gate-$stamp"
    docker compose -p "$proj" -f "$run/work/.ticket-to-pr/compose.yml" up -d --wait >/dev/null
    net="${proj}_default"
  fi
  box "tp-gate-$stamp" "$run/work" "$run/home" "$net" "$GATE_TIMEOUT" -e LINT_BASE=HEAD -- \
    ./scripts/check.sh > "$run/gate.log" 2>&1 || status=$?
  [ -z "$proj" ] || docker compose -p "$proj" -f "$run/work/.ticket-to-pr/compose.yml" down -v >/dev/null 2>&1 || true
  tail -25 "$run/gate.log" >&2
  if [ "$status" = 0 ]; then say "GATE PASSED in the box (log $run/gate.log)"; rm -rf "$run/work"
  else say "GATE FAILED in the box (exit $status). Log and copy kept in $run"; fi
  return "$status"
}

main() {
  local agent=claude open_pr=1 rebuild=0 gate=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) agent="$2"; shift 2 ;;
      --no-pr) open_pr=0; shift ;;
      --rebuild) rebuild=1; shift ;;
      --gate-only) gate=1; shift ;;
      -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
      -*) die "unknown option $1" ;;
      *) break ;;
    esac
  done
  if [ "$gate" = 1 ]; then
    [ $# = 1 ] || die "usage: run.sh --gate-only <repo-dir>"
    [ -x "$1/scripts/check.sh" ] || die "$1 has no executable scripts/check.sh: run install.sh first"
    need_docker; ensure_image "$rebuild"; gate_only "$(cd "$1" && pwd)"; return
  fi
  [ $# -ge 2 ] || die "usage: run.sh [--agent claude|codex] [--no-pr] <repo-dir> <ticket.md>... | run.sh --gate-only <repo-dir>"
  case "$agent" in claude|codex) ;; *) die "--agent is claude or codex" ;; esac
  local repo; repo="$(cd "$1" && pwd)"; shift
  [ -x "$repo/scripts/check.sh" ] || die "$repo has no executable scripts/check.sh: install the kit first"
  for t in "$@"; do [ -f "$t" ] || die "no ticket file $t"; done
  need_docker; ensure_image "$rebuild"
  local t failed=0
  for t in "$@"; do work_ticket "$agent" "$repo" "$t" "$open_pr" || failed=$((failed + 1)); done
  say "$(( $# - failed )) of $# tickets done"
  [ "$failed" = 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
