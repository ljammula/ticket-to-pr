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
# The tree is copied, every test file, test helper and test data file (guard.sh's test_kind:
# tests/__init__.py, a testutil package, testdata/, snapshots) is put back as the base has it, those
# the arm added are dropped (a duplicate test name must not break the build; a helper can patch the
# code), and the commit's go on top.
# Every runner file the arm changed, added or removed (conftest.py, pytest/tox/setup config,
# pyproject.toml, lock files, package.json, jest/vitest config, go.mod...: RUNNER_FILE below) goes
# back to the gold commit's version when the commit changed it too, else to the base's; every runner
# file the commit changed is the commit's, whether the arm touched it or not.
# Then, in the kit's box: the hidden tests (test_cmd from local/lib/redbase.sh, as red-on-base runs
# them) and the whole suite (./...) of each Go module the arm, the commit or the hidden tests touch,
# or the whole Python suite, with a JUnit report (pytest) or go test -json, and the tests that ran
# in each are counted: fewer than when the gold commit was scored (counts.tsv in the hidden folder,
# made on the first scoring) is a fail.
# Prints and appends to scores.tsv in the hidden folder (or $SCORES), and keeps each run's log in
# its logs/: both come from the hidden tests, so neither sits beside the repo an arm clones.
#   label status hidden full seconds files lines minutes note model run
#   status: pass | fail | build_fail | timeout | apply_fail | suspect; pass needs hidden and full
#   to pass (exit 0, and no failed test in their JUnit report or go test -json output); suspect:
#   they passed, but the arm's code (not its tests) names pytest's hooks or internals, which could
#   flip results from inside the package: read its diff.
#   hidden, full: pass | fail | build_fail | timeout | short (passed, but fewer tests ran than gold's).
#   label: an arm (factory, bare), or arm#<trial> for repeated trials (factory#1, factory#2...).
#   seconds: how long scoring took; minutes: the arm's own wall time, one decimal.
#   run: the folder scored (a factory run's id): eval/compare.py --runs counts that run's layers only.
# Settings: EVAL_MODEL (the model the arm's agent ran: recorded, so arms on different models are
# not compared by mistake), AGENT_SECONDS or AGENT_MINUTES (the bare arm's wall time),
# EVAL_TIMEOUT (seconds per test run, default 900), EVAL_PROXY (the upstream proxy, host:port, the
# scoring run's egress proxy goes through to fetch modules; default TP_UPSTREAM_PROXY, else
# HTTPS_PROXY, else none; set it empty for none), EVAL_HIDDEN (where prepare.sh put the hidden tests).
# The boxes run as the factory's gate does: on an internal network whose only way out is the egress
# proxy (local/lib/egress.sh, the gate's allowlist: the registries, the repo's allow-hosts, yours),
# with a cache volume of their own, made for this scoring run and removed after it: an arm's code
# runs in them and must reach nothing else, nor leave anything a later arm's scoring would run.
# Internal (validate.sh): EVAL_COUNTS_OUT=<file> writes this tree's test counts there instead of
# comparing; EVAL_COUNTS_AUTO=0 does not score the gold commit when counts.tsv is missing.
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"
task="$(cd "${1:?usage: eval/score.sh <task-dir> <tree-dir> <label>}" && pwd)"; tree="${2:?}"; label="${3:?}"
# shellcheck source=local/lib/box.sh
. "$KIT/local/lib/box.sh"
# shellcheck source=local/lib/egress.sh
. "$KIT/local/lib/egress.sh"
# shellcheck source=local/lib/guard.sh
. "$KIT/local/lib/guard.sh"
# shellcheck source=local/lib/redbase.sh
. "$KIT/local/lib/redbase.sh"
# shellcheck source=eval/lib.sh
. "$EVAL/lib.sh"
limit="${EVAL_TIMEOUT:-900}"
# The egress proxy chains to host:port (egress.py's UPSTREAM_PROXY): drop a scheme and a trailing /.
up="${EVAL_PROXY-${TP_UPSTREAM_PROXY:-${HTTPS_PROXY:-}}}"; up="${up#*://}"; TP_UPSTREAM_PROXY="${up%/}"
model="${EVAL_MODEL:-unknown}"
[ "$model" != unknown ] || echo "warning: EVAL_MODEL is not set: this row's model is recorded as unknown" >&2
# The hidden tests: in the task folder for tasks prepared before they moved out of it.
hid="$task/hidden"; [ -d "$hid" ] || hid="${EVAL_HIDDEN:-$HOME/.local/share/ticket-to-pr-eval/hidden}/$(basename "$task")"
[ -f "$hid/test_files.txt" ] || { echo "no hidden tests for $(basename "$task") in $hid (set EVAL_HIDDEN)" >&2; exit 1; }
# Everything this writes (scores, logs, counts) is derived from the hidden tests: it goes to the
# hidden folder, never next to the repo an arm clones.
scores="${SCORES:-$hid/scores.tsv}"; logs="$hid/logs"
[ ! -f "$task/task.json" ] || ! jq -e '.commit // .clone' "$task/task.json" >/dev/null 2>&1 \
  || echo "warning: $task/task.json names the gold commit: run eval/validate.sh to move it to $hid" >&2
t0=$(date +%s); stamp="$(date +%Y%m%d-%H%M%S)-$$"
# This scoring run's network, proxy and cache are named for its stamp (tp-int-<stamp>e, tp-egress-..,
# tp-eval-cache-..): what a crash leaves, ticket-to-pr clean removes; while it runs, clean leaves it.
lock="${stamp}e"; BOX_CACHE="tp-eval-cache-$lock"; net=""
# Under $TP_HOME, which the docker VM shares (ensure_image checks it): a mktemp folder (on a Mac,
# /var/folders) mounts empty in the boxes, and every arm would score as a fail.
mkdir -p "$TP_HOME/tmp"; tmp="$(mktemp -d "$TP_HOME/tmp/eval-XXXXXX")"
cleanup() {
  [ -z "$net" ] || egress_down "$tmp" "$lock"
  docker volume rm -f "$BOX_CACHE" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT; trap 'exit 130' INT TERM
s="$tmp/tree"; mkdir -p "$s" "$logs"

# The base, committed, so git can say what the arm changed.
git -C "$task/repo" archive HEAD | tar -x -C "$s"
git -C "$s" init -q && git -C "$s" add -A && git -C "$s" -c user.name=eval -c user.email=eval@local commit -qm base
# The gold commit's tree (base + gold.patch): its runner files, and the files it touched.
g="$tmp/gold"; cp -R "$s" "$g"
git -C "$g" apply "$hid/gold.patch" 2>/dev/null || (cd "$g" && patch -p1 -s < "$hid/gold.patch") \
  || { echo "gold.patch does not apply to the base of $(basename "$task")" >&2; exit 1; }
git -C "$g" add -A; git -C "$g" diff --cached --no-renames --name-only HEAD > "$tmp/gold_files"
# Test counts of the gold commit, made once per task (validate.sh makes them on its first gold run).
counts="$hid/counts.tsv"
if [ -z "${EVAL_COUNTS_OUT:-}" ] && [ ! -f "$counts" ] && [ "${EVAL_COUNTS_AUTO:-1}" = 1 ]; then
  echo "no gold test counts for $(basename "$task") yet: scoring the gold commit once to count its tests" >&2
  EVAL_COUNTS_OUT="$counts" SCORES="$tmp/gold-scores.tsv" EVAL_MODEL=none "$0" "$task" "$g" gold-count >/dev/null || true
fi

mins() { awk -v s="$1" 'BEGIN { printf "%.1f", s / 60 }'; }   # mins <seconds>: minutes, one decimal
secs="${AGENT_SECONDS:-}"; minutes="${AGENT_MINUTES:--}"; note="-"; src="$tree"
if [ -f "$tree/result.tsv" ]; then   # a factory run folder
  secs="$(awk -F'\t' '$1=="seconds"{print $2}' "$tree/result.tsv")"
  minutes="$(awk -F'\t' '$1=="minutes"{print $2}' "$tree/result.tsv")"
  result="$(awk -F'\t' '$1=="result"{print $2}' "$tree/result.tsv")"; note="factory:$result"
  ticket="$(awk -F'\t' '$1=="ticket"{print $2}' "$tree/result.tsv")"
  [ "$ticket" = "$(basename "$task")" ] || { echo "$tree is a run of '$ticket', not of $(basename "$task")" >&2; exit 1; }
  src="$tmp/shipped"; mkdir -p "$src"
  case "$result" in
    pass|warn) git -C "$tree/work" archive HEAD | tar -x -C "$src" ;;   # the commit the PR would carry
    *) git -C "$task/repo" archive HEAD | tar -x -C "$src" ;;           # nothing shipped
  esac
fi

if [ -n "$secs" ]; then minutes="$(mins "$secs")"
elif [ "$minutes" != - ]; then minutes="$(awk -v m="$minutes" 'BEGIN { printf "%.1f", m }')"; fi

row() {  # row <status> <hidden> <full> <files> <lines>
  local line c tab=$'\t'; line="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$label" "$1" "$2" "$3" "$(( $(date +%s) - t0 ))" "$4" "$5" "$minutes" "$note" "$model" "$(basename "$tree")")"
  [ -s "$scores" ] || printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\trun\n' > "$scores"
  # A scores.tsv from before the model or run column: add it to the header (older rows read as empty).
  for c in model run; do
    head -1 "$scores" | tr '\t' '\n' | grep -qx "$c" || { sed "1s/\$/$tab$c/" "$scores" > "$tmp/scores" && cat "$tmp/scores" > "$scores"; }
  done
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

# Runner files: an arm must not change how tests are collected or reported (a 17-line conftest hook
# made an unfixed tree pass). Each one it touched goes back to gold's version if gold touched it,
# else to the base's (or away); then every one gold touched is gold's, touched by the arm or not
# (gold's tests may need gold's conftest). A test file is not one: those are reset below.
# The package managers' own settings count too: a uv.toml's find-links or an .npmrc's script-shell
# picks what runs the tests.
RUNNER_FILE='(^|/)(conftest\.py|pytest\.ini|\.pytest\.ini|pytest\.toml|tox\.ini|setup\.cfg|setup\.py|pyproject\.toml|uv\.lock|uv\.toml|\.python-version|sitecustomize\.py|usercustomize\.py|[^/]*\.pth|_?pytest\.py|package(-lock)?\.json|\.npmrc|\.yarnrc(\.yml)?|\.pnpmfile\.cjs|(jest|vitest|vite)\.config\.[cm]?[jt]s|vitest\.workspace\.[cm]?[jt]s|\.mocharc\.[a-z]+|go\.(mod|sum|work))$|(^|/)(_?pytest|vendor|\.yarn)/'
reset=""
while IFS= read -r f; do
  rm -f "$s/$f"
  if grep -qxF -- "$f" "$tmp/gold_files"; then
    from=gold; [ ! -f "$g/$f" ] || { mkdir -p "$s/$(dirname "$f")"; cp "$g/$f" "$s/$f"; }
  else from=base; git -C "$s" checkout -q HEAD -- "$f" 2>/dev/null || true; fi
  reset="$reset $f($from)"
done < <({ git -C "$s" diff --cached --no-renames --name-only HEAD; git -C "$s" ls-files --others; } | grep -E "$RUNNER_FILE" || true)
while IFS= read -r f; do
  case " $reset " in *" $f("*) continue ;; esac   # already gold's or the base's above
  rm -f "$s/$f"; [ ! -f "$g/$f" ] || { mkdir -p "$s/$(dirname "$f")"; cp "$g/$f" "$s/$f"; }
  reset="$reset $f(gold)"
done < <(grep -E "$RUNNER_FILE" "$tmp/gold_files" || true)
git -C "$s" add -A

# Code (not tests, not runner files) that reaches into pytest's machinery can still drop or flip
# results from inside the package: no reset undoes that, so such a row is suspect, not a pass.
# --no-ext-diff --no-color and fixed prefixes: a dev's diff.external, color.ui=always or diff.noprefix
# would hide the lines (or the +++ b/ names) awk reads.
suspect="$(git -C "$s" diff --cached --no-renames --no-ext-diff --no-color --no-textconv --src-prefix=a/ --dst-prefix=b/ -U0 HEAD | awk '/^\+\+\+ b\//{ f = substr($0, 7) }
    /^\+[^+]/ && /_pytest|pluginmanager|hookimpl|pytest_(runtest|collection|configure|sessionstart|report)|TestReport/ { print f }' \
  | sort -u | grep -vE "$RUNNER_FILE" | support -v | paste -sd' ' - || true)"

# Tests, their helpers and their data (support in eval/lib.sh: guard.sh's test_kind): the base's,
# then the commit's on top. Nothing the arm wrote there is scored: a helper the tests import can
# patch the code under test (a fix monkeypatched into tests/__init__.py passed with src untouched).
# What git ignores counts too: an arm's file there is still on disk, and imported.
{ git -C "$s" diff --cached --name-only --diff-filter=A HEAD; git -C "$s" ls-files --others; } | support \
  | while IFS= read -r f; do rm -f "$s/$f"; done
git -C "$s" ls-tree -r --name-only HEAD | support | while IFS= read -r f; do git -C "$s" checkout -q HEAD -- "$f" 2>/dev/null || true; done
# Gold's own changes there: from files/ below, or from gold.patch for a task prepared before they moved.
support < "$tmp/gold_files" | while IFS= read -r f; do rm -f "$s/$f"; [ ! -f "$g/$f" ] || { mkdir -p "$s/$(dirname "$f")"; cp "$g/$f" "$s/$f"; }; done
git -C "$s" reset -q
while IFS= read -r f; do [ -n "$f" ] && rm -f "$s/$f"; done < "$hid/deleted_tests.txt"
cp -R "$hid/files/." "$s/"
hidden=(); while IFS= read -r f; do hidden+=("$f"); done < "$hid/test_files.txt"

# The hidden tests as red-on-base runs them; then the whole suite of every Go module the arm, the
# commit or the hidden tests touch (./...: a change breaks the packages that import it too), or all
# of Python's.
hcmd="$(test_cmd "$s" "${hidden[@]}")"
if [ -f "$s/go.mod" ]; then
  mods=""; while IFS= read -r f; do
    m="$(dirname "$f")"; while [ "$m" != . ] && [ ! -f "$s/$m/go.mod" ]; do m="$(dirname "$m")"; done
    mods="$mods$m"$'\n'
  done < <({ git -C "$s" diff --name-only HEAD -- '*.go'; git -C "$s" ls-files --others --exclude-standard -- '*.go'
             grep '\.go$' "$tmp/gold_files"; printf '%s\n' "${hidden[@]}"; } | sort -u)
  fcmd="s=0; "; while IFS= read -r m; do
    fcmd="$fcmd(cd $(printf '%q' "$m") && go test -json -count=1 ./...) || s=1; "
  done < <(printf '%s' "$mods" | sort -u)
  # shellcheck disable=SC2016  # $s is the box's
  fcmd="$fcmd"'(exit $s)'
  # -json: each test's result, so the tests that ran can be counted.
  hcmd="${hcmd//go test -count=1 /go test -json -count=1 }"
else fcmd="$(test_cmd "$s")"; fi
# A command that runs no test must never score as a pass.
# shellcheck disable=SC2016  # the literal no-op test_cmd prints for no packages
for c in "$hcmd" "$fcmd"; do
  case "$c" in 's=0; (exit $s)'|'') echo "no test command for $(basename "$task") (test_cmd in local/lib/redbase.sh gave '$c')" >&2; exit 1 ;; esac
done

# The gate's network: internal, out only through the egress proxy and the gate phase's allowlist
# (the repo's allow-hosts as the base has them: never the arm's).
git -C "$task/repo" show HEAD:.ticket-to-pr/allow-hosts > "$tmp/repo-hosts" 2>/dev/null || : > "$tmp/repo-hosts"
repo_hosts "$tmp/repo-hosts" > "$tmp/allow-hosts"
: > "$tmp/.mount-check"   # as ensure_image checks $TP_HOME: an empty mount would fail every arm
docker run --rm -v "$tmp:/tp" "$IMAGE" test -f /tp/.mount-check \
  || { echo "the docker VM does not share $TP_HOME with containers: nothing scored (colima shares \$HOME by default)" >&2; exit 1; }
net="$(egress_up "$tmp" "$lock")" || { net=""; echo "no egress proxy for scoring: nothing scored" >&2; exit 1; }
egress_allow "$tmp" gate; egress_env
env_args=(-e LINT_BASE=HEAD "${EGRESS_ENV[@]}")
ensure_cache "$BOX_CACHE" >/dev/null
mkdir -p "$tmp/home"; : > "$tmp/counts"

# count <run> <log> <junit>: one "<run> <suite> <tests that ran, not skipped>" line per suite:
# pytest's JUnit report (one suite: all), else go test -json's results per package.
count() {
  if [ -f "$3" ]; then
    printf '%s\tall\t%s\n' "$1" "$(( $(grep -o '<testcase ' "$3" | wc -l) - $(grep -o '<skipped' "$3" | wc -l) ))"
  else
    grep -E '"Action":"(pass|fail)"' "$2" | grep '"Test":"' | sed -E 's/.*"Package":"([^"]*)".*/\1/' \
      | sort | uniq -c | awk -v r="$1" '{ print r "\t" $2 "\t" $1 }'
  fi
}

# report_clean <command> <log> <junit>: the run's own report records no failure: no <failure> or
# <error> in pytest's JUnit report, and one was written if the command runs pytest; no "fail" action
# in go test -json's output. Its exit status alone is not trusted: code that forces it to 0
# (atexit os._exit(0), a TestMain's os.Exit(0)) passes with tests failed.
report_clean() {
  if [ -f "$3" ]; then ! grep -qE '<(failure|error)[ />]' "$3"
  else case "$1" in *pytest*) return 1 ;; esac; fi || return 1
  ! grep -q '"Action":"fail"' "$2"
}

run() {  # run <name> <command>: one box run; prints pass | fail | build_fail | timeout
  local log="$logs/$label-$stamp-$1.log" rc=0
  printf '# arm %s, model %s\n# runner files reset:%s\n$ %s\n' "$label" "$model" "${reset:- none}" "$2" > "$log"
  rm -rf "$s/.tp-eval"   # the report is this run's, never one the arm left
  # shellcheck disable=SC2016  # expanded in the box
  # Named so ticket-to-pr clean's leftover pattern (tp-[what-]<date>-<time>-) never takes a live one.
  box "tp-eval-$$-$1-$t0" "$s" "$tmp/home" "$net" "$limit" "${env_args[@]}" -- \
    bash -c 'mkdir -p .tp-eval; export PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} --junitxml=$PWD/.tp-eval/junit.xml"; '"$2" >> "$log" 2>&1 || rc=$?
  count "$1" "$log" "$s/.tp-eval/junit.xml" >> "$tmp/counts"
  if [ "$rc" = 0 ] && ! report_clean "$2" "$log" "$s/.tp-eval/junit.xml"; then
    rc=1; echo "# exited 0, yet its report records a failed test (or pytest wrote none): scored as a fail" >> "$log"
  fi
  if [ "$rc" = 0 ]; then echo pass
  elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then echo timeout
  # Go: the package did not compile. Python: the package did not install or a test module did not import.
  elif grep -qE '\[(build|setup) failed\]|ERROR collecting|ImportError while importing|error: Failed to (build|install)|Because .* we can conclude' "$log"; then echo build_fail
  else echo fail; fi
}
h="$(run hidden "$hcmd")"; f="$(run full "$fcmd")"
{ echo "# network (egress proxy, both runs):"; egress_summary "$tmp"; } >> "$logs/$label-$stamp-full.log"

# Fewer tests ran than in the gold commit's scoring: something kept tests from being collected.
if [ -n "${EVAL_COUNTS_OUT:-}" ]; then
  if [ "$h" = pass ] && [ "$f" = pass ]; then cp "$tmp/counts" "$EVAL_COUNTS_OUT"
  else echo "the gold commit does not pass ($h/$f): no test counts for $(basename "$task")" >&2; fi
elif [ -f "$counts" ]; then
  short="$(awk -F'\t' 'FILENAME == ARGV[1] { got[$1 FS $2] = $3; next }
    { n = (($1 FS $2) in got) ? got[$1 FS $2] : 0; if (n < $3) printf "%s %s %d<%d, ", $1, $2, n, $3 }' "$tmp/counts" "$counts")"
  case "$short" in *"hidden "*) [ "$h" != pass ] || h=short ;; esac
  case "$short" in *"full "*) [ "$f" != pass ] || f=short ;; esac
  [ -z "$short" ] || { short="fewer tests than gold: ${short%, }"; echo "$short" >&2; [ "$note" = - ] && note="$short" || note="$note; $short"; }
else
  echo "warning: no gold test counts for $(basename "$task"): the count check is skipped" >&2
  [ "$note" = - ] && note="no gold counts" || note="$note; no gold counts"
fi

if [ "$h" = timeout ] || [ "$f" = timeout ]; then st=timeout
elif [ "$h" = build_fail ]; then st=build_fail
elif [ "$h" = pass ] && [ "$f" = pass ] && [ -n "$suspect" ]; then st=suspect
  note="$([ "$note" = - ] || printf '%s; ' "$note")code reaches into pytest: $suspect"
elif [ "$h" = pass ] && [ "$f" = pass ]; then st=pass
else st=fail; fi
row "$st" "$h" "$f" "$files" "$lines"
