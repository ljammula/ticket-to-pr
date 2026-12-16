#!/usr/bin/env bash
# Prove a prepared task is usable before any agent sees it:
#
#   eval/validate.sh <task-dir>
#
#   1. fail-to-pass: the base tree with the hidden tests fails, the base plus the gold patch with
#      them passes; each three times, so a flaky task is dropped rather than scored. The first gold
#      run writes counts.tsv (the tests that ran) to the hidden folder; the later two must match it.
#   2. the stock gate: local/run.sh --gate-only on the untouched repo/. A failure here is not the
#      task's fault: it is what onboarding this repo costs, so it is recorded, not hidden. Make the
#      per-repo edit a person would (.ticket-to-pr/kit/scripts/check.sh), write what you changed in
#      <task-dir>/onboarding.md, and rerun with EVAL_GATE_ONLY=1: the result is then recorded as
#      gate_after_onboarding, next to gate_stock.
# Writes validate.txt and validate.tsv to the task's hidden folder (they say what the hidden tests
# do), never beside the repo an arm clones; exits 0 only when the task is fail-to-pass and not
# flaky. Takes run.sh's settings from the environment (TP_HOME, TP_CA_DIR, TP_UPSTREAM_PROXY...).
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"
task="$(cd "${1:?usage: eval/validate.sh <task-dir>}" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

hid="$task/hidden"; [ -d "$hid" ] || hid="${EVAL_HIDDEN:-$HOME/.local/share/ticket-to-pr-eval/hidden}/$(basename "$task")"   # as score.sh finds it
out="$hid/validate.txt"
f2p=-; flaky=-
# A task prepared before task.json moved: its gold commit and clone go to the hidden folder.
if [ -f "$task/task.json" ] && jq -e '.commit // .clone' "$task/task.json" >/dev/null 2>&1; then
  [ -f "$hid/task.json" ] || cp "$task/task.json" "$hid/task.json"
  jq '{id, type, title, ticket, base} | with_entries(select(.value != null))' "$hid/task.json" > "$tmp/task.json"
  cat "$tmp/task.json" > "$task/task.json"; echo "moved the gold commit's details from $task/task.json to $hid/task.json" >&2
fi
# ...and what scoring wrote beside the repo (the hidden tests' logs, scores, validate.*) moves too.
for f in scores.tsv validate.txt validate.tsv; do
  [ ! -f "$task/$f" ] || [ -f "$hid/$f" ] || { mv "$task/$f" "$hid/$f"; echo "moved $task/$f to $hid/" >&2; }
done
if [ -d "$task/logs" ]; then
  mkdir -p "$hid/logs"; mv "$task/logs/"* "$hid/logs/" 2>/dev/null || true
  rmdir "$task/logs" 2>/dev/null && echo "moved $task/logs to $hid/logs" >&2
fi
key=gate_stock; [ ! -f "$task/onboarding.md" ] || key=gate_after_onboarding
if [ "${EVAL_GATE_ONLY:-0}" != 1 ]; then
  export SCORES="$hid/validate.tsv"; rm -f "$SCORES"
  mkdir -p "$tmp/base" "$tmp/gold"
  git -C "$task/repo" archive HEAD | tar -x -C "$tmp/base"
  git -C "$task/repo" archive HEAD | tar -x -C "$tmp/gold"
  git -C "$tmp/gold" apply "$hid/gold.patch" 2>/dev/null \
    || (cd "$tmp/gold" && patch -p1 -s < "$hid/gold.patch") \
    || { echo "gold.patch does not apply to the base" > "$out"; cat "$out"; exit 1; }
  # The first gold run records how many tests ran (counts.tsv), which every later score must reach.
  rm -f "$hid/counts.tsv"
  for i in 1 2 3; do
    if [ "$i" = 1 ]; then c="$hid/counts.tsv"; else c=""; fi
    EVAL_MODEL=none EVAL_COUNTS_AUTO=0 EVAL_COUNTS_OUT="$c" "$EVAL/score.sh" "$task" "$tmp/gold" "gold-$i" >/dev/null
    EVAL_MODEL=none EVAL_COUNTS_AUTO=0 "$EVAL/score.sh" "$task" "$tmp/base" "base-$i" >/dev/null
  done
  # Base: the hidden tests must not pass. Gold: everything must pass, every time.
  base_pass="$(awk -F'\t' '$1 ~ /^base-/ && $3 ~ /^(pass|flaky|quarantined)$/' "$SCORES" | wc -l | tr -d ' ')"   # flaky: score.sh
  gold_pass="$(awk -F'\t' '$1 ~ /^gold-/ && $2 == "pass"' "$SCORES" | wc -l | tr -d ' ')"
  f2p=no; flaky=no
  [ "$base_pass" = 0 ] && [ "$gold_pass" = 3 ] && f2p=yes
  { [ "$base_pass" = 0 ] || [ "$base_pass" = 3 ]; } && { [ "$gold_pass" = 0 ] || [ "$gold_pass" = 3 ]; } || flaky=yes
  [ "$flaky" = no ] || f2p=no
  { echo "fail_to_pass	$f2p"; echo "flaky	$flaky"
    echo "base	$(awk -F'\t' '$1 ~ /^base-/ {printf "%s/%s ", $3, $4}' "$SCORES")"
    echo "gold	$(awk -F'\t' '$1 ~ /^gold-/ {printf "%s/%s ", $3, $4}' "$SCORES")"; } > "$out"
else
  grep -v "^${key}" "$out" > "$tmp/keep" 2>/dev/null || true; cp "$tmp/keep" "$out"
fi

# The stock gate on the untouched base, as an onboarding person would first run it.
gate=pass; "$KIT/local/run.sh" --gate-only "$task/repo" > "$tmp/gate.out" 2>&1 || gate=fail
log="$(sed -n 's/.*(log \(.*gate\.log\)).*/\1/p; s/.*Log and copy kept in \(.*\)$/\1\/gate.log/p' "$tmp/gate.out" | tail -1)"
printf '%s\t%s\n%s_log\t%s\n' "$key" "$gate" "$key" "${log:--}" >> "$out"
if [ "$gate" = fail ]; then
  # The step the gate stopped at, and the end of the output: a hint; the log has the cause.
  src="$tmp/gate.out"; [ ! -f "$log" ] || src="$log"
  why="$(awk '/^== /{step=$0} END{print step}' "$src")"
  printf '%s_why\t%s | %s\n' "$key" "${why:-see log}" "$(tail -3 "$tmp/gate.out" | tr '\n' ' ' | cut -c1-300)" >> "$out"
fi
cat "$out"
[ "$f2p" != no ]
