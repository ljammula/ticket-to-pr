#!/usr/bin/env bash
# One trial of one arm on one hard-set task, with Claude Code as the agent, then its score.
#
#   eval/hard/run.sh prepare                     # once: clone the repos, prepare and validate the tasks
#   eval/hard/run.sh factory <id> <trial>        # local/run.sh --agent claude, then eval/score.sh
#   eval/hard/run.sh factory-mem <id> <trial>    # the same with TP_MEMORY=on (local/lib/memory.sh)
#   eval/hard/run.sh factory-noise <id> <trial>  # the same with another repo's lessons (a control)
#   eval/hard/run.sh factory-best <id> <trial>   # the same with TP_BEST_OF=${EVAL_BEST_OF:-3} (local/lib/bestof.sh)
#   eval/hard/run.sh bare <id> <trial>           # claude -p in a plain clone, then score.sh and barecheck.sh
#   eval/hard/run.sh compare [--a A --b B]       # eval/compare.py over every scored trial (default factory, bare)
#
# TP_MODEL picks the model for both arms (e.g. TP_MODEL=sonnet); it is passed to claude --model and
# recorded as EVAL_MODEL. Same model in both arms, or the comparison means nothing.
# EVAL_SET is another set's folder, with its tasks/ (e.g. EVAL_SET=$PWD/eval/fresh); default this one.
# Work lives in EVAL_HARD (default ~/.cache/ticket-to-pr-<the set's folder name>): src/ (clones), tasks/, arms/, logs/.
# Hidden tests go to EVAL_HIDDEN as eval/README.md says. Needs the kit's usual setup (TP_HOME, docker,
# a Claude token for --agent claude: see local/agents/claude.sh); the bare arm's claude runs as you.
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../.." && pwd)"; HARD="${EVAL_SET:-$KIT/eval/hard}"
W="${EVAL_HARD:-$HOME/.cache/ticket-to-pr-$(basename "$HARD")}"; mkdir -p "$W/src" "$W/tasks" "$W/arms" "$W/logs"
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
factory|factory-mem|factory-noise|factory-best)
  # factory-mem: TP_MEMORY=on with a store of its own per task and trial, emptied first, so no trial
  # learns from another trial of the same ticket. One ticket per repo here, so this arm tests the
  # second attempt's note of what the first changed and what failed; lessons across tickets need
  # tickets in a row from one repo. factory-noise: the same length of notes, from another repo
  # (noise.jsonl), unchecked: tells a real effect from more text in the prompt.
  arm="$1"; id="${2:?id}"; n="${3:?trial}"; mem=(TP_MEMORY=off)
  case "$arm" in
    factory-mem) m="$W/mem/$id-$n"; rm -rf "$m"; mem=(TP_MEMORY=on "TP_MEMORY_DIR=$m") ;;
    factory-noise) mem=(TP_MEMORY=off "TP_MEMORY_NOISE=$KIT/eval/hard/noise.jsonl" "TP_MEMORY_DIR=$W/mem/noise-$id-$n") ;;
    # factory-best: N attempts at once, the pick scored; the run folder holds them all (attempt-<k>/).
    factory-best) mem=(TP_MEMORY=off "TP_BEST_OF=${EVAL_BEST_OF:-3}") ;;
  esac
  env "${mem[@]}" TP_MODEL="$model" "$KIT/local/run.sh" --agent claude --no-pr "$W/tasks/$id/repo" "$W/tasks/$id/repo/backlog/$id.md" \
    > "$W/logs/$arm-$id-$n.log" 2>&1 || true
  # shellcheck disable=SC2012  # the runner names these folders: no odd characters
  run="$(ls -td "$TP_HOME"/runs/*-"$id" | head -1)"
  "$KIT/eval/score.sh" "$W/tasks/$id" "$run" "$arm#$n" ;;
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
compare)   # compare [--a factory-mem --b factory]: any two arms (default factory against bare)
  shift; "$KIT/eval/compare.py" --margin 0.10 --runs "$TP_HOME/runs" "$@" "$W"/tasks/*/ ;;
*) sed -n '2,16p' "$0"; exit 2 ;;
esac
