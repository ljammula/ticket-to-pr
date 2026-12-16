#!/usr/bin/env bash
# Score one arm's result on a task against the commit's own tests, which no agent saw.
#
#   eval/score.sh <task-dir> <tree-dir> <label>
#
# <tree-dir> is either
#   - a folder holding the arm's code (the bare arm's clone, or anything else): scored as it is;
#   - a factory run folder ($TP_HOME/runs/<stamp>-<id>, the one holding result.tsv): what the
#     factory shipped is scored, i.e. the commit in its work/ when the run was DONE, else the
#     untouched base (it shipped nothing). Its time comes from result.tsv (seconds when the run
#     recorded them, else its whole minutes).
#
# The tree is copied, every test file is put back as the base has it, test files the arm added are
# dropped (a duplicate test name must not break the build), and the commit's test files go on top.
# Then, in the kit's box: the hidden tests (test_cmd from local/lib/redbase.sh, as red-on-base runs
# them) and the suite of the packages touched (Go) or the whole suite (Python).
# Prints and appends to <task-dir>/scores.tsv (or $SCORES):
#   label status hidden full seconds files lines minutes note model
#   status: pass | fail | build_fail | timeout | apply_fail; pass needs hidden and full to pass.
#   seconds: how long scoring took; minutes: the arm's own wall time, one decimal.
# Settings: EVAL_MODEL (the model the arm's agent ran: recorded, so arms on different models are
# not compared by mistake), AGENT_SECONDS or AGENT_MINUTES (the bare arm's wall time),
# EVAL_TIMEOUT (seconds per test run, default 900), EVAL_NET (docker network, default host),
# EVAL_PROXY (the proxy the scoring box uses to fetch modules; default TP_UPSTREAM_PROXY, else
# HTTPS_PROXY, else none; set it empty for none), EVAL_HIDDEN (where prepare.sh put the hidden tests).
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"
task="$(cd "${1:?usage: eval/score.sh <task-dir> <tree-dir> <label>}" && pwd)"; tree="${2:?}"; label="${3:?}"
# shellcheck source=local/lib/box.sh
. "$KIT/local/lib/box.sh"
# shellcheck source=local/lib/guard.sh
. "$KIT/local/lib/guard.sh"
# shellcheck source=local/lib/redbase.sh
. "$KIT/local/lib/redbase.sh"
BOX_CACHE="${EVAL_CACHE:-tp-eval-cache}"   # its own: never the agents' or the gate's cache
limit="${EVAL_TIMEOUT:-900}"; net="${EVAL_NET:-host}"
proxy="${EVAL_PROXY-${TP_UPSTREAM_PROXY:-${HTTPS_PROXY:-}}}"
case "$proxy" in ''|*://*) ;; *) proxy="http://$proxy" ;; esac   # TP_UPSTREAM_PROXY is host:port
model="${EVAL_MODEL:-unknown}"
[ "$model" != unknown ] || echo "warning: EVAL_MODEL is not set: this row's model is recorded as unknown" >&2
# The hidden tests: in the task folder for tasks prepared before they moved out of it.
hid="$task/hidden"; [ -d "$hid" ] || hid="${EVAL_HIDDEN:-$HOME/.local/share/ticket-to-pr-eval/hidden}/$(basename "$task")"
[ -f "$hid/test_files.txt" ] || { echo "no hidden tests for $(basename "$task") in $hid (set EVAL_HIDDEN)" >&2; exit 1; }
scores="${SCORES:-$task/scores.tsv}"
t0=$(date +%s); stamp="$(date +%Y%m%d-%H%M%S)-$$"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
s="$tmp/tree"; mkdir -p "$s" "$task/logs"

# The base, committed, so git can say what the arm changed.
git -C "$task/repo" archive HEAD | tar -x -C "$s"
git -C "$s" init -q && git -C "$s" add -A && git -C "$s" -c user.name=eval -c user.email=eval@local commit -qm base

mins() { awk -v s="$1" 'BEGIN { printf "%.1f", s / 60 }'; }   # mins <seconds>: minutes, one decimal
secs="${AGENT_SECONDS:-}"; minutes="${AGENT_MINUTES:--}"; note="-"; src="$tree"
if [ -f "$tree/result.tsv" ]; then   # a factory run folder
  secs="$(awk -F'\t' '$1=="seconds"{print $2}' "$tree/result.tsv")"
  minutes="$(awk -F'\t' '$1=="minutes"{print $2}' "$tree/result.tsv")"
  result="$(awk -F'\t' '$1=="result"{print $2}' "$tree/result.tsv")"; note="factory:$result"
  src="$tmp/shipped"; mkdir -p "$src"
  case "$result" in
    pass|warn) git -C "$tree/work" archive HEAD | tar -x -C "$src" ;;   # the commit the PR would carry
    *) git -C "$task/repo" archive HEAD | tar -x -C "$src" ;;           # nothing shipped
  esac
fi

if [ -n "$secs" ]; then minutes="$(mins "$secs")"
elif [ "$minutes" != - ]; then minutes="$(awk -v m="$minutes" 'BEGIN { printf "%.1f", m }')"; fi

row() {  # row <status> <hidden> <full> <files> <lines>
  local line; line="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$label" "$1" "$2" "$3" "$(( $(date +%s) - t0 ))" "$4" "$5" "$minutes" "$note" "$model")"
  [ -s "$scores" ] || printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\n' > "$scores"
  # A scores.tsv from before the model column: add it to the header (older rows read as unknown).
  head -1 "$scores" | grep -q 'model$' || { sed '1s/$/\tmodel/' "$scores" > "$tmp/scores" && cat "$tmp/scores" > "$scores"; }
  echo "$line" >> "$scores"; echo "$line"
}

if [ ! -d "$src" ] || { [ ! -f "$src/go.mod" ] && [ ! -f "$src/pyproject.toml" ] && [ ! -f "$src/setup.py" ]; }; then
  row apply_fail - - 0 0; exit 0
fi
rsync -a --delete --exclude .git --exclude .venv --exclude node_modules --exclude __pycache__ \
  --exclude .pytest_cache --exclude .ticket-to-pr --exclude backlog --exclude '.ticket*' --exclude coverage.out \
  "$src/" "$s/"
git -C "$s" add -A
read -r files lines < <(git -C "$s" diff --cached --numstat HEAD | awk '{n++; l += ($1=="-"?0:$1) + ($2=="-"?0:$2)} END {print n+0, l+0}')

# Tests: the base's, then the commit's on top. The arm's own tests are not what is scored.
git -C "$s" diff --cached --name-only --diff-filter=A HEAD | grep -E "$TEST_FILE" | while IFS= read -r f; do rm -f "$s/$f"; done || true
git -C "$s" ls-tree -r --name-only HEAD | grep -E "$TEST_FILE" | while IFS= read -r f; do git -C "$s" checkout -q HEAD -- "$f" 2>/dev/null || true; done || true
git -C "$s" reset -q
while IFS= read -r f; do [ -n "$f" ] && rm -f "$s/$f"; done < "$hid/deleted_tests.txt"
cp -R "$hid/files/." "$s/"
hidden=(); while IFS= read -r f; do hidden+=("$f"); done < "$hid/test_files.txt"

# The hidden tests as red-on-base runs them; then the touched packages' suite (Go) or all (Python).
hcmd="$(test_cmd "$s" "${hidden[@]}")"
if [ -f "$s/go.mod" ]; then
  touched=(); while IFS= read -r f; do [ -d "$s/$(dirname "$f")" ] && touched+=("$f"); done < <(
    { git -C "$s" diff --name-only HEAD -- '*.go'; git -C "$s" ls-files --others --exclude-standard -- '*.go'; printf '%s\n' "${hidden[@]}"; } | sort -u)
  fcmd="$(test_cmd "$s" "${touched[@]}")"
else fcmd="$(test_cmd "$s")"; fi
# A command that runs no test must never score as a pass.
# shellcheck disable=SC2016  # the literal no-op test_cmd prints for no packages
for c in "$hcmd" "$fcmd"; do
  case "$c" in 's=0; (exit $s)'|'') echo "no test command for $(basename "$task") (test_cmd in local/lib/redbase.sh gave '$c')" >&2; exit 1 ;; esac
done

env_args=(-e LINT_BASE=HEAD)
[ -z "$proxy" ] || env_args+=(-e "HTTPS_PROXY=$proxy" -e "https_proxy=$proxy" -e "HTTP_PROXY=$proxy" -e "http_proxy=$proxy" -e "NO_PROXY=localhost,127.0.0.1")
ensure_cache "$BOX_CACHE" >/dev/null
mkdir -p "$tmp/home"

run() {  # run <name> <command>: one box run; prints pass | fail | build_fail | timeout
  local log="$task/logs/$label-$stamp-$1.log" rc=0
  printf '# arm %s, model %s\n$ %s\n' "$label" "$model" "$2" > "$log"
  box "tp-eval-$stamp-$1" "$s" "$tmp/home" "$net" "$limit" "${env_args[@]}" -- bash -c "$2" >> "$log" 2>&1 || rc=$?
  if [ "$rc" = 0 ]; then echo pass
  elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo timeout
  # Go: the package did not compile. Python: the package did not install or a test module did not import.
  elif grep -qE '\[(build|setup) failed\]|ERROR collecting|ImportError while importing|error: Failed to (build|install)|Because .* we can conclude' "$log"; then echo build_fail
  else echo fail; fi
}
h="$(run hidden "$hcmd")"; f="$(run full "$fcmd")"

if [ "$h" = timeout ] || [ "$f" = timeout ]; then st=timeout
elif [ "$h" = build_fail ]; then st=build_fail
elif [ "$h" = pass ] && [ "$f" = pass ]; then st=pass
else st=fail; fi
row "$st" "$h" "$f" "$files" "$lines"
