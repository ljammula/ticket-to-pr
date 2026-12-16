#!/usr/bin/env bash
# What the factory's checks would have said on a bare arm's final tree: the guard (as run.sh runs it,
# against the task's base) and the repo's gate (local/run.sh --gate-only, in the box, on the base
# plus the arm's change). eval/compare.py puts it beside the arm's hidden score: a tree the gate
# passes and the hidden tests fail is a defect the bare agent plus CI would have shipped.
#
#   eval/barecheck.sh <task-dir> <tree-dir> <label>      e.g. ... ~/arms/<id>-bare-1 bare#1
#
# Appends to barecheck.tsv in the task's hidden folder (as score.sh finds it):
#   label run guard gate why
#   guard: refused | warned | clean; gate: pass | fail | skipped (EVAL_GATE=0: the guard only)
#   why: the guard's first reason or warning, and the gate's log
# Takes run.sh's settings from the environment (TP_HOME, TP_CA_DIR, TP_UPSTREAM_PROXY...).
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"
task="$(cd "${1:?usage: eval/barecheck.sh <task-dir> <tree-dir> <label>}" && pwd)"
tree="$(cd "${2:?usage: eval/barecheck.sh <task-dir> <tree-dir> <label>}" && pwd)"; label="${3:?}"
[ ! -f "$tree/result.tsv" ] || { echo "$tree is a factory run: its checks ran; give a bare arm's folder" >&2; exit 1; }
# shellcheck source=local/lib/box.sh
. "$KIT/local/lib/box.sh"   # say
# shellcheck source=local/lib/guard.sh
. "$KIT/local/lib/guard.sh"
hid="$task/hidden"; [ -d "$hid" ] || hid="${EVAL_HIDDEN:-$HOME/.local/share/ticket-to-pr-eval/hidden}/$(basename "$task")"
[ -d "$hid" ] || { echo "no hidden folder for $(basename "$task") in $hid (set EVAL_HIDDEN)" >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# overlay <dir>: the arm's files on <dir> (its deletions too), never git's or the runner's own.
overlay() {
  rsync -a --delete --exclude .git --exclude .venv --exclude node_modules --exclude __pycache__ \
    --exclude .pytest_cache --exclude .ticket-to-pr --exclude backlog --exclude '.ticket*' --exclude coverage.out "$tree/" "$1/"
}

# The guard, on the base committed and the arm's tree on top.
w="$tmp/w"; mkdir -p "$w"; git -C "$task/repo" archive HEAD | tar -x -C "$w"
git -C "$w" init -q && git -C "$w" add -A && git -C "$w" -c user.name=eval -c user.email=eval@local commit -qm base
overlay "$w"
g=clean; why=""
if ! why="$(guard "$w" HEAD 2>&1)"; then g=refused
else why="$(guard_warnings "$w" HEAD)"; [ -z "$why" ] || g=warned; fi
why="$(printf '%s\n' "$why" | awk 'NF { print; exit }' | tr '\t' ' ' | cut -c1-160)"

# The gate: the task's repo (its kit included) with the arm's change in the working tree, as a
# person runs --gate-only before opening a PR.
gate=skipped
if [ "${EVAL_GATE:-1}" != 0 ]; then
  r="$tmp/repo"; cp -R "$task/repo" "$r"; overlay "$r"
  gate=pass; "$KIT/local/run.sh" --gate-only "$r" > "$tmp/gate.out" 2>&1 || gate=fail
  log="$(sed -n 's/.*(log \(.*gate\.log\)).*/\1/p; s/.*Log and copy kept in \(.*\)$/\1\/gate.log/p' "$tmp/gate.out" | tail -1)"
  [ -z "$log" ] || why="${why:+$why; }gate log $log"
fi
[ -s "$hid/barecheck.tsv" ] || printf 'label\trun\tguard\tgate\twhy\n' > "$hid/barecheck.tsv"
line="$(printf '%s\t%s\t%s\t%s\t%s' "$label" "$(basename "$tree")" "$g" "$gate" "${why:--}")"
echo "$line" >> "$hid/barecheck.tsv"; echo "$line"
