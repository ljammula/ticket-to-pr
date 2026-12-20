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
#   label status hidden full seconds files lines minutes note model run usd tok_in tok_out tok_cache_read tok_cache_write
#   status: pass | fail | build_fail | timeout | apply_fail | suspect | error; pass needs hidden and full
#   to pass (exit 0, and no failed test in their JUnit report or go test -json output; or flaky or
#   quarantined, below); suspect:
#   they passed, but the arm's code (not its tests) names pytest's hooks or internals, which could
#   flip results from inside the package: read its diff.
#   hidden, full: pass | flaky | quarantined | fail | build_fail | timeout | short (passed, but fewer
#   tests ran than gold's) | error (the run, a rerun or a base run failed on the network or setup, infra
#   below, twice: not scored, neither pass nor fail; rescore it). Go only, judged as the Go gate
#   judges (stacks/go/check.sh): a run whose
#   every failed test is in no test file the hidden tests, gold or the arm wrote or changed (so never a
#   hidden test), with no build failure, race or timeout, reruns its failed packages, up to twice;
#   quarantined: every failure is listed in the base's .ticket-to-pr/flaky-tests (never the arm's),
#   and one rerun without them passed; flaky: a rerun passed and each unlisted failed test also fails
#   on the base, in a box with a fresh cache, in 1 of 3 runs. Both count as passed; the note names the
#   tests, and the logs (<label>-<stamp>-full-rerun1.log, -full-base.log) show the runs. Python runs
#   are never rerun.
#   label: an arm (factory, bare), or arm#<trial> for repeated trials (factory#1, factory#2...).
#   seconds: how long scoring took; minutes: the arm's own wall time, one decimal.
#   run: the folder scored (a factory run's id): eval/compare.py --runs counts that run's layers only.
#   usd, tok_*: the arm's model spend where its agent reported it (local/lib/spend.sh: dollars; tokens
#   in, not from the cache; out; cache read; cache write), "-" where not: a factory run's cost.tsv, or
#   AGENT_LOG below. Tracked, never a limit.
# Settings: EVAL_MODEL (the model the arm's agent ran: recorded, so arms on different models are
# not compared by mistake), AGENT_SECONDS or AGENT_MINUTES (the bare arm's wall time), AGENT_LOG and
# EVAL_AGENT (the agent's own output, e.g. claude -p --output-format json's, and its plug-in name in
# local/agents/: its spend is recorded; given for a factory run, it replaces the run's cost.tsv),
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
# shellcheck source=local/lib/spend.sh
. "$KIT/local/lib/spend.sh"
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
  docker volume rm -f "$BOX_CACHE" "tp-eval-base-$lock" >/dev/null 2>&1 || true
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
  EVAL_COUNTS_OUT="$counts" SCORES="$tmp/gold-scores.tsv" EVAL_MODEL=none AGENT_LOG='' "$0" "$task" "$g" gold-count >/dev/null || true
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

# Model spend (local/lib/spend.sh), where the agent reported it: AGENT_LOG, the agent's own output
# (EVAL_AGENT names its plug-in in local/agents/), else a factory run's cost.tsv. "-": not recorded.
spend=$'-\t-\t-\t-\t-'
if [ -n "${AGENT_LOG:-}" ]; then
  case "${EVAL_AGENT:-}" in ''|*[!a-z0-9-]*) echo "AGENT_LOG needs EVAL_AGENT, the agent that wrote it: claude, codex, copilot, opencode or pi" >&2; exit 1 ;; esac
  [ -f "$KIT/local/agents/$EVAL_AGENT.sh" ] || { echo "no agent '$EVAL_AGENT' in local/agents/" >&2; exit 1; }
  [ -f "$AGENT_LOG" ] || { echo "AGENT_LOG: no file $AGENT_LOG" >&2; exit 1; }
  # shellcheck source=/dev/null
  spend="$( . "$KIT/local/agents/$EVAL_AGENT.sh"; ! declare -F agent_usage >/dev/null || agent_usage "$AGENT_LOG" 2>/dev/null | head -1 | spend_clean)"
  case "$spend" in *[0-9]*) ;; *) spend=$'-\t-\t-\t-\t-'; echo "warning: $AGENT_LOG reports no spend that $EVAL_AGENT's agent_usage reads" >&2 ;; esac
elif [ -f "$tree/result.tsv" ] && [ -f "$tree/cost.tsv" ]; then
  spend="$(spend_total "$tree/cost.tsv" | cut -f2-6)"
  k="$(spend_total "$tree/cost.tsv" | cut -f7)"
  case "$k" in "0 of "*) ;; *) [ "${k%% of *}" = "${k##* of }" ] || note="$note; spend: $k agent sessions reported" ;; esac
fi
IFS=$'\t' read -r sp_in sp_out sp_cr sp_cw sp_usd <<< "$spend"

if [ -n "$secs" ]; then minutes="$(mins "$secs")"
elif [ "$minutes" != - ]; then minutes="$(awk -v m="$minutes" 'BEGIN { printf "%.1f", m }')"; fi

row() {  # row <status> <hidden> <full> <files> <lines>
  local line c tab=$'\t'; line="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$label" "$1" "$2" "$3" "$(( $(date +%s) - t0 ))" "$4" "$5" "$minutes" "$note" "$model" "$(basename "$tree")" \
    "$sp_usd" "$sp_in" "$sp_out" "$sp_cr" "$sp_cw")"
  [ -s "$scores" ] || printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\trun\tusd\ttok_in\ttok_out\ttok_cache_read\ttok_cache_write\n' > "$scores"
  # A scores.tsv from before the model, run or spend columns: add them to the header (older rows read as empty).
  for c in model run usd tok_in tok_out tok_cache_read tok_cache_write; do
    grep -qx "$c" < <(head -1 "$scores" | tr '\t' '\n') || { sed "1s/\$/$tab$c/" "$scores" > "$tmp/scores" && cat "$tmp/scores" > "$scores"; }
  done
  echo "$line" >> "$scores"; echo "$line"
}

if [ ! -d "$src" ] || { [ ! -f "$src/go.mod" ] && [ ! -f "$src/pyproject.toml" ] && [ ! -f "$src/setup.py" ] && [ ! -f "$src/package.json" ]; }; then
  row apply_fail - - 0 0; exit 0
fi
rsync -a --delete --exclude .git --exclude .venv --exclude node_modules --exclude __pycache__ \
  --exclude .pytest_cache --exclude .ticket-to-pr --exclude backlog --exclude '.ticket*' --exclude coverage.out \
  "$src/" "$s/"
git -C "$s" add -A
read -r files nlines < <(git -C "$s" diff --cached --numstat HEAD | awk '{n++; l += ($1=="-"?0:$1) + ($2=="-"?0:$2)} END {print n+0, l+0}')
# The arm's own Go test files: a test they define is never excused as flaky (excuse, below).
{ git -C "$s" diff --cached --no-renames --name-only HEAD; git -C "$s" ls-files --others; } | grep '_test\.go$' > "$tmp/arm_tests" || true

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
# Never excused as flaky: the tests the hidden test files, gold's and the arm's test files define.
{ printf '%s\n' "${hidden[@]}"; grep '_test\.go$' "$tmp/gold_files" || true; cat "$tmp/arm_tests"; } | sort -u | while IFS= read -r f; do
  [ ! -f "$s/$f" ] || sed -nE 's/^func ((Test|Example|Fuzz|Benchmark)[A-Za-z0-9_]*)\(.*/\1/p' "$s/$f"; done | sort -u > "$tmp/owned"
# The tests a person set aside as flaky: the base's .ticket-to-pr/flaky-tests, never the arm's copy.
{ git -C "$task/repo" show HEAD:.ticket-to-pr/flaky-tests 2>/dev/null || true; } | flaky_listed > "$tmp/listed"
# Each Go module: "<folder> <module path>", to know where a failed package reruns.
find "$s" -name .git -prune -o -name vendor -prune -o -name go.mod -print | while IFS= read -r f; do
  printf '%s %s\n' "$(dirname "${f#"$s"/}")" "$(awk '$1 == "module" { print $2; exit }' "$f")"; done > "$tmp/gomods"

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
egress_allow "$tmp" gate; egress_env ""   # scoring starts no services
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

# infra <log>: the run failed on the infrastructure, not on the code: a module or package download
# that could not reach the egress proxy (lookup egress ...: server misbehaving), with the setup or
# build failure it caused.
infra() {
  grep -qE 'lookup egress|proxyconnect tcp|server misbehaving|TLS handshake timeout|Temporary failure in name resolution|error sending request for url' "$1" \
    && grep -qE '\[(setup|build) failed\]|go: [^ ]+@[^ ]+: |error: Failed to (fetch|download|build|install)|Could not (fetch|install)|ERROR collecting' "$1"
}
# try_box <box> <dir> <home> <log> <command> [cache]: bash -c <command> in a box on <dir>, its output
# appended to <log>. A run that failed on the infrastructure runs once more (the first one's log kept
# as <log>-infra.log); failing so twice, it sets infra_twice. Its status is the last run's.
try_box() {
  local name="$1" dir="$2" home="$3" log="$4" cmd="$5" cache="${6:-$BOX_CACHE}" head rc try
  head="$(cat "$log")"; infra_twice=""
  for try in 1 2; do
    rc=0; rm -rf "$dir/.tp-eval"   # the report is this run's, never one the arm or a first try left
    # Named so ticket-to-pr clean's leftover pattern (tp-[what-]<date>-<time>-) never takes a live one.
    BOX_CACHE="$cache" box "$name$([ "$try" = 1 ] || echo -retry)-$t0" "$dir" "$home" "$net" "$limit" "${env_args[@]}" -- bash -c "$cmd" >> "$log" 2>&1 || rc=$?
    { [ "$rc" != 0 ] && infra "$log"; } || return "$rc"
    if [ "$try" = 2 ]; then infra_twice=1; echo "# failed on the network or setup again (the infrastructure, not the code): not scored" >> "$log"; return "$rc"; fi
    mv "$log" "${log%.log}-infra.log"
    printf '%s\n# the first try failed on the network or setup (%s): one more\n' "$head" "$(basename "${log%.log}-infra.log")" > "$log"
  done
}

run() {  # run <name> <command>: one box run; prints pass | fail | build_fail | timeout | error
  local log="$logs/$label-$stamp-$1.log" rc=0
  printf '# arm %s, model %s\n# runner files reset:%s\n$ %s\n' "$label" "$model" "${reset:- none}" "$2" > "$log"
  # shellcheck disable=SC2016  # expanded in the box
  try_box "tp-eval-$$-$1" "$s" "$tmp/home" "$log" \
    'mkdir -p .tp-eval; export PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} --junitxml=$PWD/.tp-eval/junit.xml"; '"$2" || rc=$?
  if [ -n "$infra_twice" ]; then echo "$1: a network or setup failure, twice: not scored (infrastructure)" >> "$tmp/why"; echo error; return; fi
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

# A Go run that failed only in tests that may be flaky is judged as the Go gate judges one
# (stacks/go/check.sh), so a timing test that fails under load does not decide a score.
# unexcused <failed tests> <log>: why these failures are never excused; nothing when they may be.
unexcused() {
  local p t
  [ -n "$1" ] || { echo "it names no failed test"; return; }
  if grep -qE '\[(build|setup) failed\]|WARNING: DATA RACE|panic: test timed out' "$2"; then echo "a build failure, a race or a go test timeout"; return; fi
  while read -r p t; do
    [ -n "$t" ] || { echo "package $p failed naming no test"; return; }
    ! grep -qxF "$t" "$tmp/owned" || { echo "$t is a hidden test, or in a test file gold or the arm changed"; return; }
    [ -n "$(gomod "$p")" ] || { echo "no Go module here holds $p"; return; }
  done <<< "$1"
}
gomod() {  # gomod <package>: the folder of the module that holds it (the longest module path)
  awk -v p="$1" 'p == $2 || index(p, $2 "/") == 1 { if (length($2) > n) { n = length($2); d = $1 } } END { if (n) print d }' "$tmp/gomods"
}
listed() { grep -qxF -e "* $2" -e "$1 $2" "$tmp/listed"; }   # listed <package> <Test>
# pick <listed|unlisted> <failed tests>: those the base's .ticket-to-pr/flaky-tests lists, or the others.
pick() {
  local p t; while read -r p t; do
    [ -n "$t" ] || continue; if listed "$p" "$t"; then [ "$1" = unlisted ] || echo "$p $t"; else [ "$1" = listed ] || echo "$p $t"; fi
  done <<< "$2"
}
# gocmd <failed tests> <flags> <tests to skip>: go test -json, once per failed package in its module.
gocmd() {
  local p ts sk c="s=0; "
  for p in $(printf '%s\n' "$1" | cut -d' ' -f1 | sort -u); do
    ts="$(printf '%s\n' "$3" | awk -v p="$p" '$1 == p { print $2 }' | sort -u | paste -sd'|' -)"
    sk=""; [ -z "$ts" ] || sk=" -skip '^($ts)\$'"
    c="$c(cd $(printf '%q' "$(gomod "$p")") && go test -json $2$sk $p) || s=1; "
  done
  # shellcheck disable=SC2016  # $s is the box's
  printf '%s(exit $s)' "$c"
}
# excuse <name> <status>: a failed run whose every failed test is excusable (unexcused says none is
# not) reruns its failed packages, up to twice, with the tests the base's .ticket-to-pr/flaky-tests
# lists skipped (then once only, when every failure is listed). It is "quarantined" when the rerun
# passes and only listed tests had failed; "flaky" when it passes and each other test that failed also
# fails on the base in one of 3 runs (in a box of its own, with a fresh cache); else what it was.
# What it did goes to the run's log and to $tmp/why; the hidden tests themselves are never excused.
excuse() {
  local name="$1" st="$2" log="$logs/$label-$stamp-$1.log" fs all u why="" n=0 max=2 rlog rc=0 cmd p t
  if [ "$st" != fail ] || ! grep -q '"Action":' "$log"; then echo "$st"; return 0; fi
  fs="$(go_failed < "$log")"; all="$fs"
  why="$(unexcused "$fs" "$log")"
  [ -n "$(pick unlisted "$fs")" ] || max=1
  while [ -z "$why" ]; do
    [ "$n" -lt "$max" ] || { why="failed again on rerun $n"; break; }
    n=$((n + 1)); rlog="$logs/$label-$stamp-$name-rerun$n.log"; rc=0
    cmd="$(gocmd "$fs" "-count=1" "$(pick listed "$all")")"
    printf '# rerun %s of %s: %s failed\n$ %s\n' "$n" "$name" "$(printf '%s\n' "$fs" | paste -sd, -)" "$cmd" > "$rlog"
    try_box "tp-eval-$$-$name-rerun$n" "$s" "$tmp/home" "$rlog" "$cmd" || rc=$?
    [ -z "$infra_twice" ] || { why=infra; break; }
    fs="$(go_failed < "$rlog")"
    # passed: its packages' counts stand beside the failed run's (one that crashed ran fewer tests)
    [ "$rc" != 0 ] || [ -n "$fs" ] || { count "$name" "$rlog" "$tmp/none" >> "$tmp/counts"; break; }
    why="$(unexcused "$fs" "$rlog")"; all="$(printf '%s\n%s\n' "$all" "$fs" | sort -u)"
  done
  u="$(pick unlisted "$all")"
  if [ -z "$why" ] && [ -n "$u" ]; then   # the same tests on the base: they must fail there too, now and then
    if [ ! -d "$tmp/base/.git" ]; then
      mkdir -p "$tmp/base" "$tmp/home-base"; git -C "$task/repo" archive HEAD | tar -x -C "$tmp/base"
      git -C "$tmp/base" init -q && git -C "$tmp/base" add -A && git -C "$tmp/base" -c user.name=eval -c user.email=eval@local commit -qm base
      ensure_cache "tp-eval-base-$lock" >/dev/null
    fi
    rlog="$logs/$label-$stamp-$name-base.log"; cmd="$(gocmd "$u" "-count=3 -run '^($(printf '%s\n' "$u" | cut -d' ' -f2 | sort -u | paste -sd'|' -))\$'" "")"
    printf '# %s on the base, 3 runs\n$ %s\n' "$(printf '%s\n' "$u" | paste -sd, -)" "$cmd" > "$rlog"
    try_box "tp-eval-$$-$name-base" "$tmp/base" "$tmp/home-base" "$rlog" "$cmd" "tp-eval-base-$lock" || true
    fs="$(go_failed < "$rlog")"; [ -z "$infra_twice" ] || why=infra
    [ -n "$why" ] || while read -r p t; do grep -qxF "$p $t" <<< "$fs" || { why="$t did not fail on the base in 3 runs"; break; }; done <<< "$u"
  fi
  all="$(printf '%s\n' "$all" | awk '{ print $NF }' | sort -u | paste -sd, - | sed 's/,/, /g')"
  if [ "$why" = infra ]; then st=error; why="$name failed ($all); its rerun or base run failed on the network or setup, twice: not scored (infrastructure)"
  elif [ -n "$why" ]; then st=fail; why="$name failed ($all), not excused: $why"
  elif [ -n "$u" ]; then st=flaky; why="$name flaky: $all failed, passed on rerun $n, and fail on the base too, in 1 of 3 runs or more"
  else st=quarantined; why="$name quarantined: $all failed, listed in the base's .ticket-to-pr/flaky-tests; passed without them"; fi
  echo "# $why" >> "$log"; echo "$why" >> "$tmp/why"; echo "$st"
}
ok_run() { case "$1" in pass|flaky|quarantined) return 0 ;; esac; return 1; }   # a run that passed

h="$(run hidden "$hcmd")"; f="$(run full "$fcmd")"
h="$(excuse hidden "$h")"; f="$(excuse full "$f")"
{ echo "# network (egress proxy, every run):"; egress_summary "$tmp"; } >> "$logs/$label-$stamp-full.log"

# Fewer tests ran than in the gold commit's scoring: something kept tests from being collected.
# A suite counted twice (a passing rerun beside its failed run) counts its larger number.
awk -F'\t' '{ k = $1 FS $2; if (!(k in n)) o[++i] = k; if (!(k in n) || $3 > n[k]) n[k] = $3 } END { for (j = 1; j <= i; j++) print o[j] FS n[o[j]] }' "$tmp/counts" > "$tmp/counts.max"
mv "$tmp/counts.max" "$tmp/counts"
if [ -n "${EVAL_COUNTS_OUT:-}" ]; then
  if ok_run "$h" && ok_run "$f"; then cp "$tmp/counts" "$EVAL_COUNTS_OUT"
  else echo "the gold commit does not pass ($h/$f): no test counts for $(basename "$task")" >&2; fi
elif [ "$h" = error ] || [ "$f" = error ]; then :   # not scored: its counts say nothing
elif [ -f "$counts" ]; then
  short="$(awk -F'\t' 'FILENAME == ARGV[1] { got[$1 FS $2] = $3; next }
    { n = (($1 FS $2) in got) ? got[$1 FS $2] : 0; if (n < $3) printf "%s %s %d<%d, ", $1, $2, n, $3 }' "$tmp/counts" "$counts")"
  case "$short" in *"hidden "*) ! ok_run "$h" || h=short ;; esac
  case "$short" in *"full "*) ! ok_run "$f" || f=short ;; esac
  [ -z "$short" ] || { short="fewer tests than gold: ${short%, }"; echo "$short" >&2; [ "$note" = - ] && note="$short" || note="$note; $short"; }
else
  echo "warning: no gold test counts for $(basename "$task"): the count check is skipped" >&2
  [ "$note" = - ] && note="no gold counts" || note="$note; no gold counts"
fi

[ ! -s "$tmp/why" ] || { w="$(paste -sd';' - < "$tmp/why" | sed 's/;/; /g')"; [ "$note" = - ] && note="$w" || note="$note; $w"; }
if [ "$h" = error ] || [ "$f" = error ]; then st=error   # the infrastructure failed: rescore it
elif [ "$h" = timeout ] || [ "$f" = timeout ]; then st="timeout"
elif [ "$h" = build_fail ]; then st=build_fail
elif ok_run "$h" && ok_run "$f" && [ -n "$suspect" ]; then st=suspect
  note="$([ "$note" = - ] || printf '%s; ' "$note")code reaches into pytest: $suspect"
elif ok_run "$h" && ok_run "$f"; then st=pass
else st=fail; fi
row "$st" "$h" "$f" "$files" "$nlines"
