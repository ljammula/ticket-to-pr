#!/usr/bin/env bash
# One trial of one arm on one hard-set task, with Claude Code as the agent, then its score.
#
#   eval/hard/run.sh prepare                     # once: clone the repos, prepare and validate the tasks
#   eval/hard/run.sh factory <id> <trial>        # local/run.sh --agent claude, then eval/score.sh
#   eval/hard/run.sh bare <id> <trial>           # claude -p in a plain clone, then score.sh and barecheck.sh
#   eval/hard/run.sh compare                     # eval/compare.py over every scored trial
#
# TP_MODEL picks the model for both arms (e.g. TP_MODEL=sonnet); it is passed to claude --model and
# recorded as EVAL_MODEL. Same model in both arms, or the comparison means nothing.
# Work lives in EVAL_HARD (default ~/.cache/ticket-to-pr-hard): src/ (clones), tasks/, arms/, logs/.
# Hidden tests go to EVAL_HIDDEN as eval/README.md says. Needs the kit's usual setup (TP_HOME, docker,
# a Claude token for --agent claude: see local/agents/claude.sh); the bare arm's claude runs as you.
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../.." && pwd)"; HARD="$KIT/eval/hard"
W="${EVAL_HARD:-$HOME/.cache/ticket-to-pr-hard}"; mkdir -p "$W/src" "$W/tasks" "$W/arms" "$W/logs"
model="${TP_MODEL:-}"; export EVAL_MODEL="${model:-default}"
ids() { for f in "$HARD"/tasks/*.json; do basename "$f" .json; done; }

case "${1:-}" in
prepare)
  for id in $(ids); do
    t="$HARD/tasks/$id.json"; repo="$(jq -r .repo "$t")"; src="$W/src/$(basename "$repo")"
    [ -d "$src/.git" ] || git clone -q "$repo" "$src"
    git -C "$src" cat-file -e "$(jq -r .commit "$t")^{commit}" 2>/dev/null || git -C "$src" fetch -q origin
    jq --arg c "$src" '.clone = $c' "$t" > "$W/logs/$id.task.json"
    [ -d "$W/tasks/$id" ] || "$KIT/eval/prepare.sh" "$W/logs/$id.task.json" "$W/tasks/$id"
    "$KIT/eval/validate.sh" "$W/tasks/$id" > "$W/logs/$id.validate.log" 2>&1 && echo "$id: valid" || echo "$id: validate failed, see $W/logs/$id.validate.log"
  done ;;
factory)
  id="${2:?id}"; n="${3:?trial}"
  TP_MODEL="$model" "$KIT/local/run.sh" --agent claude --no-pr "$W/tasks/$id/repo" "$W/tasks/$id/repo/backlog/$id.md" \
    > "$W/logs/factory-$id-$n.log" 2>&1 || true
  run="$(ls -td "$TP_HOME"/runs/*-"$id" | head -1)"
  "$KIT/eval/score.sh" "$W/tasks/$id" "$run" "factory#$n" ;;
bare)
  id="${2:?id}"; n="${3:?trial}"; d="$W/arms/$id-bare-$n"
  "$KIT/eval/bare.sh" "$W/tasks/$id" "$d" >/dev/null
  # The same instructions as the factory's agent, less what only the kit provides (AGENTS.md, skills, check.sh).
  p="Work the ticket in .ticket.md. Follow the repo's own instruction files where they exist: CLAUDE.md, AGENTS.md, CONTRIBUTING, .github/copilot-instructions.md, and README.md for build, test and dev setup. You own this codebase and will maintain it. Build and test with ./.ticket-run '<command>' (a container with this folder at /work). Do not run git add, git commit or git push. Make sure the repo's own tests and linters pass before you finish."
  args=(-p "$p" --output-format json --max-turns 150 --permission-mode bypassPermissions)
  [ -z "$model" ] || args+=(--model "$model")
  start=$(date +%s)
  (cd "$d" && claude "${args[@]}" --disallowedTools "Bash(git commit:*)" "Bash(git push:*)" "Bash(gh:*)") > "$W/logs/bare-$id-$n.json" 2>&1 || true
  AGENT_SECONDS=$(( $(date +%s) - start )) AGENT_LOG="$W/logs/bare-$id-$n.json" EVAL_AGENT=claude \
    "$KIT/eval/score.sh" "$W/tasks/$id" "$d" "bare#$n"
  "$KIT/eval/barecheck.sh" "$W/tasks/$id" "$d" "bare#$n" ;;
compare)
  "$KIT/eval/compare.py" --margin 0.10 --runs "$TP_HOME/runs" "$W"/tasks/*/ ;;
*) sed -n '2,13p' "$0"; exit 2 ;;
esac
