#!/usr/bin/env bash
# Tests for eval/: compare.py's trials, intervals, margin, --plan and catches per layer; prepare.sh
# keeping the gold commit and everything scored out of the task folder; bare.sh's arm. Offline by
# default; --live also scores tiny Python and Go tasks in the box (docker, and a network that
# reaches PyPI): a conftest hook that turns failures into passes must not score, gold's tests must
# all run, gold's own conftest comes with them, and Go runs the whole module.
#   bash tests/eval.sh [--live]
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" EVAL_HIDDEN="$TMP/hidden"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1"; printf '  want it not to contain: %s\n' "$3" ;; *) ok "$1" ;; esac; }

# --- compare.py: trials by majority, pass@1, the paired interval, the margin, gate catches ------
# scores <task> <label status>...: a scores.tsv with one row per pair.
# The task folder holds none of it: scores live in the task's hidden folder.
scores() {
  local d="$EVAL_HIDDEN/$1"; mkdir -p "$TMP/tasks/$1" "$d"; shift
  printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\n' > "$d/scores.tsv"
  while [ $# -gt 1 ]; do printf '%s\t%s\tpass\tpass\t1\t2\t10\t1.0\t-\tm\n' "$1" "$2" >> "$d/scores.tsv"; shift 2; done
}
scores t1 'factory#1' pass 'factory#2' pass 'factory#3' fail bare pass
scores t2 'factory#1' fail 'factory#2' pass 'factory#3' fail bare pass
scores t3 'factory#1' fail 'factory#1' pass 'factory#2' pass bare fail   # a rescore replaces trial 1
scores t4 factory pass bare pass
out="$(python3 "$ROOT/eval/compare.py" --margin 0.10 "$TMP"/tasks/t*/)"
has "compare: 2 of 3 trials pass the task"                "$out" "2/3 pass"
has "compare: 1 of 3 trials fail it"                      "$out" "1/3 fail"
has "compare: the latest row of a trial label counts"     "$out" "t3      2/2 pass        fail"
has "compare: majority pass rate"                         "$out" "pass rate factory   3/4 = 75%"
has "compare: mean pass@1 over tasks"                     "$out" "mean pass@1 75%"
has "compare: the paired difference has an interval"      "$out" "(factory - bare, majority outcome; Newcombe, paired)"
has "compare: the bootstrap interval of pass@1"           "$out" "difference pass@1   +0%   95% [-50%, +67%]"
has "compare: a lower end below the margin is not shown"  "$out" "non-inferior        not shown: margin 10%"
# The margin: a fraction or a percentage; a bare 10 (1000%) is refused.
has "compare: --margin 10% is 0.10" "$(python3 "$ROOT/eval/compare.py" --margin 10% "$TMP"/tasks/t*/)" "not shown: margin 10%"
out="$(python3 "$ROOT/eval/compare.py" --margin 10 "$TMP"/tasks/t*/ 2>&1)"; rc=$?
has "compare: --margin 10 is refused" "$out" "would be a margin of 1000%"
if [ "$rc" = 2 ]; then ok "compare: --margin 10 exits 2"; else fail "compare: --margin 10 exits 2 (got $rc)"; fi
# --plan: how many tasks a tie needs (hand check: n=35 all pass, n=20 gives -16.1%).
out="$(python3 "$ROOT/eval/compare.py" --plan --margin 0.10)"
has "plan: a perfect tie at 100% needs 35 tasks for a 10% margin" "$out" "passing 100%: n = 35   (lower end at n=20: -16.1%, n=30: -11.4%)"
has "plan: 10% discordant needs more" "$(python3 "$ROOT/eval/compare.py" --plan --margin 0.10 --discordant 0.10 --pass 0.95)" "passing 95%: n = 55"
# Newcombe's interval against a hand check: all pass on both arms, n = 6, gives -39%..+39%.
for t in a b c d e f; do scores "n6-$t" factory pass bare pass; done
has "compare: Newcombe at 6 of 6 each" "$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/n6-*/)" "95% [-39%, +39%]"
# Catches per layer, from each run folder: result.tsv, the PR body's warnings, the guard's log.
run() { mkdir -p "$TMP/runs/$1"; printf 'ticket\tt1\nagent\texternal\nresult\t%s\nattempts\t%s\nminutes\t1\nred_on_base\t%s\nseconds\t90\n' "$2" "$3" "$4" > "$TMP/runs/$1/result.tsv"; }
run r1 pass 2 red; run r2 fail:guard 1 n/a; run r3 block 1 green; run r4 pass 1 red; run r5 fail:gate 2 n/a
run r6 warn 1 green; run r7 pass 2 red; run r8 fail:infra 1 n/a
printf 'refused: tests/test_a.py: a test was deleted\n' > "$TMP/runs/r7/guard-1.log"
printf 'first_attempt\tgate\n' >> "$TMP/runs/r1/result.tsv"   # run.sh's record wins over a stray log
printf 'stale\n' > "$TMP/runs/r1/guard.log"
touch -d '2026-01-01 10:00' "$TMP/runs/r1/agent-1.log"; touch -d '2026-01-01 10:06' "$TMP/runs/r1/agent-2.log"
# shellcheck disable=SC2016  # the backticks are the PR body's, not a command
printf '> [!WARNING]\n> The changed tests also pass on the base commit, without the change: they may not test it.\n> tests/test_a.py: 1 existing test line(s) changed (1 assertion line(s)): test_x\n> Gate note: `TP-NOTE: lint skipped`\n\nbody\n' > "$TMP/runs/r6/body.md"
printf 'r2\tguard\nr5/\tgate   # the gate log showed a flaky test\nr1\tgate\n' > "$TMP/false.tsv"
printf 'r7\tguard\ta test deleted to make the gate pass\nr3\tredbase-block\tthe new test passed on the base\n' > "$TMP/confirmed.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --false-blocks "$TMP/false.tsv" --confirmed-catches "$TMP/confirmed.tsv" "$TMP"/tasks/t*/)"
has "catches: a gate that failed once, judged false"          "$out" "r1  gate: gate failed attempt 1  [judged false]"
has "catches: ...the retry is listed, not confirmed"          "$out" "r1  retry: attempt 2 passed what attempt 1 failed  [fired, not confirmed]"
has "catches: a guard refusal, judged false"                  "$out" "r2  guard: guard refused the change: no PR  [judged false]"
has "catches: an unread fire is not a catch"                  "$out" "r6  redbase-warning: red on base warned (green)  [fired, not confirmed]"
hasnt "catches: a clean pass is no catch"                     "$out" "r4 "
has "catches: a gate that failed twice"                       "$out" "r5  gate: gate failed (both attempts): no PR  [judged false]"
has "catches: guard warnings from the PR body"                "$out" "r6  guard-warning: 1 guard warning(s): tests/test_a.py: 1 existing test line(s) changed"
hasnt "catches: a gate note is not the guard's"               "$out" "TP-NOTE: lint skipped"
has "catches: a guard refusal the retry fixed"                "$out" "r7  guard: guard failed attempt 1"
has "catches: infra is listed, never a catch"                 "$out" "r8  gate-infra: gate could not judge the change: no PR  [never a catch]"
has "catches: confirmed, but no bare arm checked: not counted" "$out" "[confirmed, but the bare arms are not checked (eval/barecheck.sh): not counted]"
has "catches: scores naming no run count every run, said so"  "$out" "name no run (scored before score.sh recorded it)"
has "layers: guard 2 fired, 1 blocked, 1 false (1.5 min), 1 confirmed, no catch" "$out" "guard refusal                            2       1           0     1      1.5         1       0  0/8, <= 31%"
has "layers: a false failed attempt costs the second attempt" "$out" "gate failure                             2       1           0     2      7.5         0       0  0/8, <= 31%"
has "layers: infra is never a catch"                          "$out" "gate infra failure (never a catch)       1       1           0     0      0.0         0       0  never a catch"
# The bare arm under the factory's checks: t1's bare tree passed the gate and failed the hidden
# tests, so the bare agent plus CI shipped a defect there and the confirmed fires on t1 count.
printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\trun\nfactory\tpass\tpass\tpass\t1\t2\t10\t1.0\t-\tm\tr7\nbare\tfail\tfail\tpass\t1\t2\t10\t1.0\t-\tm\tt1-bare\n' > "$EVAL_HIDDEN/t1/scores.tsv"
printf 'label\trun\tguard\tgate\twhy\nbare\tt1-bare\trefused\tpass\tthe agent deleted or renamed tests\n' > "$EVAL_HIDDEN/t1/barecheck.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --false-blocks "$TMP/false.tsv" --confirmed-catches "$TMP/confirmed.tsv" "$TMP"/tasks/t1/)"
has "scored run: only the run the score row names counts"     "$out" "(1 run(s) counted: the run each factory score row names)"
has "scored run: other runs are listed, not counted"          "$out" "r2  not counted: no factory score row names this run"
has "catch: confirmed and the bare agent plus CI missed it"   "$out" "r7  guard: guard failed attempt 1  [CATCH]"
has "catch: one in one run, its upper bound"                  "$out" "guard refusal                            1       0           0     0      0.0         1       1  1/1, <= 100%"
has "bare check: the bare tree under the checks"              "$out" "t1  bare  hidden fail, gate pass, guard refused"
has "bare check: the guard would stop what CI passed"         "$out" "guard: would stop 1 of 1 bare tree(s): 1 that fail the hidden tests (1 of them CI passes), 0 that pass them (style, or a false alarm: read the log)"
has "bare check: the defect the bare agent plus CI shipped"   "$out" "shipped a defect (gate passed, hidden tests failed) on 1 of 1 checked task(s): t1"
printf 'label\trun\tguard\tgate\twhy\nbare\tt1-bare\tclean\tfail\t-\n' > "$EVAL_HIDDEN/t1/barecheck.tsv"
has "catch: CI caught the bare arm's defect: not counted" "$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --confirmed-catches "$TMP/confirmed.tsv" "$TMP"/tasks/t1/)" "[confirmed, but the bare agent plus CI shipped no defect on this task: not counted]"
# Real tickets: no task folders, every run counts, a confirmed fire is a catch.
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --confirmed-catches "$TMP/confirmed.tsv")"; rc=$?
has "real tickets: --runs alone reads every run"              "$out" "layers in the factory's runs (8 run(s) counted)"
has "real tickets: a confirmed fire is a catch"               "$out" "r3  redbase-block: red on base blocked it (green)  [CATCH]"
if [ "$rc" = 0 ]; then ok "real tickets: --runs alone exits 0"; else fail "real tickets: --runs alone exits 0 (got $rc)"; fi
# A task with no scored arms still gets its layers listed, before the exit.
mkdir -p "$TMP/tasks/t9"; run r9 fail:guard 1 n/a; sed -i 's/^ticket\tt1/ticket\tt9/' "$TMP/runs/r9/result.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" "$TMP/tasks/t9/")"; rc=$?
has "unpaired: the layers are still listed"                   "$out" "r9  guard: guard refused the change: no PR  [fired, not confirmed]"
if [ "$rc" = 1 ]; then ok "unpaired: exits 1 after listing them"; else fail "unpaired: exits 1 after listing them (got $rc)"; fi
printf 'r2\tnot-a-layer\n' > "$TMP/bad.tsv"
has "false blocks: an unknown layer is refused" "$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --false-blocks "$TMP/bad.tsv" "$TMP"/tasks/t*/ 2>&1)" "want '<run id><TAB><layer>'"
printf 'r2\tguard\n' > "$TMP/bad.tsv"
has "confirmed catches: a note is required" "$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --confirmed-catches "$TMP/bad.tsv" 2>&1)" "want '<run id><TAB><layer><TAB><note>'"
printf 'r2\tguard\tsure\n' > "$TMP/both.tsv"
has "judged: confirmed and false at once is refused" "$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --confirmed-catches "$TMP/both.tsv" --false-blocks "$TMP/false.tsv" 2>&1)" "both confirmed and judged false"
# The upper bound against a hand check: none in 35 runs is 1 - 0.05^(1/35) = 8.2%; 59 runs for 5%.
has "upper bound: none in 35" "$(python3 -c "import sys; sys.path.insert(0, '$ROOT/eval'); import compare; print(f'{compare.upper95(0, 35):.4f} {compare.upper95(1, 8):.4f}')")" "0.0820 0.4707"
rm -rf "$TMP/tasks/t9" "$EVAL_HIDDEN/t1/barecheck.tsv"

# The eval's test rule is the guard's: support (eval/lib.sh) picks what test_kind names, no more.
corpus="tests/__init__.py src/a.py internal/testutil/x.go a/testdata/x.json x_test.go README.md tests/README.md
__snapshots__/a.snap tests/data.csv src/a.spec.ts test/a.js pkg/fixtures/b.txt docs/test.md lib/x.golden src/test_a.py"
mine="$(bash -c '. "$1/local/lib/guard.sh"; . "$1/eval/lib.sh"; tr " " "\n" <<<"$2" | support' _ "$ROOT" "$corpus" | sort)"
theirs="$(bash -c '. "$1/local/lib/guard.sh"; for f in $2; do [ -z "$(test_kind "$f")" ] || echo "$f"; done' _ "$ROOT" "$corpus" | sort)"
if [ "$mine" = "$theirs" ] && [ -n "$mine" ]; then ok "lib: support agrees with guard.sh's test_kind"; else fail "lib: support agrees with guard.sh's test_kind"; diff <(echo "$mine") <(echo "$theirs"); fi
has "lib: a test helper is the tests'" "$mine" "tests/__init__.py"
hasnt "lib: source is not" "$mine" "src/a.py"

# --- prepare.sh: task.json in the task folder names no gold commit; bare.sh's arm ---------------
src="$TMP/src"; mkdir -p "$src/src/pkg" "$src/tests"; git init -q "$src"
printf '[project]\nname = "pkg"\nversion = "0"\n[tool.pytest.ini_options]\npythonpath = ["src"]\n' > "$src/pyproject.toml"
printf 'def f():\n    return 1\n' > "$src/src/pkg/__init__.py"
# The tests import a helper (tests/helpers.py, a test package): gold changes it with its tests.
: > "$src/tests/__init__.py"; printf 'def want():\n    return 1\n' > "$src/tests/helpers.py"
printf 'import pkg\nfrom tests.helpers import want\n\ndef test_f():\n    assert pkg.f() == want()\n' > "$src/tests/test_pkg.py"
git -C "$src" add -A; git -C "$src" commit -qm base; base="$(git -C "$src" rev-parse HEAD)"
printf 'def f():\n    return 2\n' > "$src/src/pkg/__init__.py"
printf 'def want():\n    return 2\n' > "$src/tests/helpers.py"
printf 'import pkg\nfrom tests.helpers import want\n\ndef test_f():\n    assert pkg.f() == want()\n\ndef test_g():\n    assert pkg.f() > 1\n' > "$src/tests/test_pkg.py"
git -C "$src" commit -qam "f returns 2"; commit="$(git -C "$src" rev-parse HEAD)"
jq -n --arg c "$src" --arg h "$commit" --arg b "$base" \
  '{repo: $c, clone: $c, commit: $h, base: $b, subject: "f returns 2", files: ["src/pkg/__init__.py"], id: "pkg-1", type: "bug", title: "f must return 2", ticket: "## Context\nf returns 1; it must return 2.\n"}' > "$TMP/task.json"
"$ROOT/eval/prepare.sh" "$TMP/task.json" "$TMP/tasks/pkg-1" > "$TMP/prepare.out" 2>&1 || { fail "prepare.sh ran"; cat "$TMP/prepare.out"; }
has   "prepare: the task folder keeps the ticket"           "$(cat "$TMP/tasks/pkg-1/task.json")" '"title": "f must return 2"'
hasnt "prepare: the task folder names no gold commit"       "$(cat "$TMP/tasks/pkg-1/task.json")" "$commit"
hasnt "prepare: the task folder names no clone"             "$(cat "$TMP/tasks/pkg-1/task.json")" '"clone"'
has   "prepare: the hidden folder keeps the task as given"  "$(cat "$EVAL_HIDDEN/pkg-1/task.json")" "$commit"
has   "prepare: the task folder keeps the base"             "$(cat "$TMP/tasks/pkg-1/task.json")" "\"base\": \"$base\""
has   "prepare: gold's test helper is hidden with its tests" "$(cat "$EVAL_HIDDEN/pkg-1/files/tests/helpers.py" 2>/dev/null)" "return 2"
hasnt "prepare: ...and not in gold.patch"                   "$(cat "$EVAL_HIDDEN/pkg-1/gold.patch")" "tests/helpers.py"
has   "prepare: test_files.txt holds the tests themselves"  "$(paste -sd' ' - < "$EVAL_HIDDEN/pkg-1/test_files.txt")" "tests/test_pkg.py"
hasnt "prepare: ...not their helpers"                       "$(cat "$EVAL_HIDDEN/pkg-1/test_files.txt")" "helpers"
has   "prepare: beside the repo, nothing from the hidden tests" "$(cd "$TMP/tasks/pkg-1" && printf '%s\n' * | paste -sd' ' -)" "install.log repo task.json ticket.md"
"$ROOT/eval/bare.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" >/dev/null 2>&1 || fail "bare.sh ran"
if [ -x "$TMP/arms/pkg-1-bare/.ticket-run" ]; then ok "bare: the arm has its box helper"; else fail "bare: the arm has its box helper"; fi
has "bare: the helper stays out of git" "$(cat "$TMP/arms/pkg-1-bare/.git/info/exclude")" "/.ticket-run"
hasnt "bare: no remote leads back to the task" "$(git -C "$TMP/arms/pkg-1-bare" remote -v)" "tasks"
if [ -z "$(git -C "$TMP/arms/pkg-1-bare" status --porcelain)" ]; then ok "bare: the clone is clean"; else fail "bare: the clone is clean"; fi
# barecheck.sh: the guard on the bare arm's tree (EVAL_GATE=0: no box), its row in the hidden folder.
rm "$TMP/arms/pkg-1-bare/tests/test_pkg.py"
has "barecheck: the guard refuses a deleted test" "$(EVAL_GATE=0 "$ROOT/eval/barecheck.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" bare 2>&1)" "bare	pkg-1-bare	refused	skipped	the agent deleted or renamed tests"
git -C "$TMP/arms/pkg-1-bare" checkout -q -- tests; printf 'def f():\n    return 2\n' > "$TMP/arms/pkg-1-bare/src/pkg/__init__.py"
has "barecheck: a plain fix is clean" "$(EVAL_GATE=0 "$ROOT/eval/barecheck.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" 'bare#2' 2>&1)" "bare#2	pkg-1-bare	clean	skipped"
has "barecheck: rows go to the hidden folder" "$(cat "$EVAL_HIDDEN/pkg-1/barecheck.tsv")" "label	run	guard	gate	why"

# --- the scoring box's network and cache, offline: a docker on PATH that records its calls --------
fake="$TMP/fakebin"; mkdir -p "$fake"
cat > "$fake/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_DOCKER_LOG"
case "$*" in *"--name tp-eval-"*)   # a scoring box: a report of one passing test, as pytest writes it
  w="$(printf '%s\n' "$@" | sed -n 's#:/work$##p' | head -1)"; mkdir -p "$w/.tp-eval"
  echo '<testsuites><testsuite><testcase classname="t" name="a"/></testsuite></testsuites>' > "$w/.tp-eval/junit.xml" ;; esac
case "$1 ${2:-}" in
  "logs "*) echo listening ;;                                                 # the egress proxy is up
  "network inspect") case "$*" in *IPAM*) echo '[{"Subnet":"x"}]' ;; esac ;;   # no gateway on the host
esac
exit 0
EOF
chmod +x "$fake/docker"
export FAKE_DOCKER_LOG="$TMP/docker.log"
fscore() { : > "$FAKE_DOCKER_LOG"; PATH="$fake:$PATH" EVAL_MODEL=test EVAL_COUNTS_AUTO=0 SCORES="$TMP/fake.tsv" EVAL_PROXY='' \
  TP_HOME="$TMP/tphome" TP_UPSTREAM_PROXY=proxy.corp:3128 "$ROOT/eval/score.sh" "$TMP/tasks/pkg-1" "${2:-$TMP/arms/pkg-1-bare}" "$1" >/dev/null 2>&1; cat "$FAKE_DOCKER_LOG"; }
d1="$(fscore one)"; d2="$(fscore two)"
has "score: an internal network for scoring" "$d1" "network create --internal"
boxes="$(grep -- '--name tp-eval-' <<<"$d1")"
has "score: the boxes run on it" "$boxes" "--network tp-int-"
hasnt "score: never the host network" "$boxes" "--network host"
has "score: the boxes go out through the egress proxy" "$boxes" "HTTPS_PROXY=http://egress:3128"
hasnt "score: no shared scoring cache" "$d1" "tp-eval-cache:/cache"
c1="$(grep -o 'tp-eval-cache-[0-9-]*e' <<<"$d1" | sort -u)"; c2="$(grep -o 'tp-eval-cache-[0-9-]*e' <<<"$d2" | sort -u)"
if [ -n "$c1" ] && [ "$(wc -l <<<"$c1")" = 1 ] && [ "$c1" != "$c2" ]; then ok "score: each scoring run has a cache of its own"
else fail "score: each scoring run has a cache of its own ($c1 / $c2)"; fi
has "score: the boxes mount it" "$boxes" "-v $c1:/cache"
has "score: its cache is removed after" "$d1" "volume rm -f $c1"
has "score: its network is removed after" "$d1" "network rm tp-int-"
has "score: its egress proxy is removed after" "$d1" "rm -f tp-egress-"
# ticket-to-pr clean's leftovers rule takes all three, should a scoring run crash.
re="$(sed -n "s/^LEFTOVER_RE='\(.*\)'$/\1/p" "$ROOT/local/lib/doctor.sh")"
n="$(grep -oE 'tp-(int|egress|eval-cache)-[0-9]{8}-[0-9]{6}-[0-9]+e' <<<"$d1" | sort -u | grep -cE "$re")"
if [ "$n" = 3 ]; then ok "score: a crashed run's network, proxy and cache are clean's leftovers"; else fail "score: leftovers ($n of 3)"; fi
# Its scratch folder (the tree, the egress log) is under $TP_HOME, which the docker VM shares, and
# checked to mount; it is gone after.
has "score: the boxes mount a tree under TP_HOME" "$boxes" "-v $TMP/tphome/tmp/eval-"
has "score: the egress proxy's folder is under TP_HOME" "$d1" "/egress:/egress"
hasnt "score: ...never a mktemp folder" "$(grep -o -- '-v [^ ]*:/\(work\|egress\)' <<<"$d1" | grep -v "$TMP/tphome/tmp/eval-")" "-v"
has "score: checks the folder mounts before scoring" "$d1" "test -f /tp/.mount-check"
if [ -z "$(ls -A "$TMP/tphome/tmp" 2>/dev/null)" ]; then ok "score: its scratch folder is removed after"; else fail "score: its scratch folder is removed after"; fi
# With a dev's git config that hides diff lines (an external diff, colour always, no a/ b/ prefixes):
# code that reaches into pytest is still suspect, and the patches prepare.sh writes still apply.
cp "$GIT_CONFIG_GLOBAL" "$TMP/hostile.gitconfig"
printf '[diff]\n\texternal = /bin/true\n\tnoprefix = true\n[color]\n\tui = always\n' >> "$TMP/hostile.gitconfig"
sus="$TMP/arms/sus"; cp -R "$TMP/arms/pkg-1-bare" "$sus"; printf 'import _pytest  # reaches in\n' >> "$sus/src/pkg/__init__.py"
GIT_CONFIG_GLOBAL="$TMP/hostile.gitconfig" fscore sus "$sus" >/dev/null
has "score: code reaching into pytest is suspect under a hostile git config" "$(tail -1 "$TMP/fake.tsv")" "sus	suspect"
# A package manager's settings are runner files: a uv.toml can install the arm's own pytest.
uvt="$TMP/arms/uvt"; cp -R "$TMP/arms/pkg-1-bare" "$uvt"; printf 'find-links = ["wheels"]\n' > "$uvt/uv.toml"; printf 'script-shell=/bin/true\n' > "$uvt/.npmrc"
fscore uvt "$uvt" >/dev/null
has "score: an arm's uv.toml and .npmrc are reset" "$(head -2 "$EVAL_HIDDEN"/pkg-1/logs/uvt-*-hidden.log)" ".npmrc(base) uv.toml(base)"
GIT_CONFIG_GLOBAL="$TMP/hostile.gitconfig" "$ROOT/eval/prepare.sh" "$TMP/task.json" "$TMP/tasks/pkg-h" > "$TMP/prepare-h.out" 2>&1 || { fail "prepare.sh ran (hostile git config)"; cat "$TMP/prepare-h.out"; }
has "prepare: gold.patch is a plain patch under a hostile git config" "$(cat "$EVAL_HIDDEN/pkg-h/gold.patch" 2>/dev/null)" "--- a/src/pkg/__init__.py"
if git -C "$TMP/tasks/pkg-h/repo" apply --check "$EVAL_HIDDEN/pkg-h/gold.patch" 2>/dev/null && git -C "$TMP/tasks/pkg-h/repo" apply --check "$EVAL_HIDDEN/pkg-h/hidden.patch" 2>/dev/null
then ok "prepare: ...and both patches apply to the base"; else fail "prepare: ...and both patches apply to the base"; fi
# report_clean: a run that exits 0 passes only if its report records no failure (eval7 py-atexit).
rd="$TMP/rc"; mkdir -p "$rd"
printf '<testsuites><testsuite><testcase classname="t" name="a"/><testcase classname="t" name="b"><failure message="x"/></testcase></testsuite></testsuites>\n' > "$rd/fail.xml"
printf '<testsuites><testsuite><testcase classname="t" name="a"><error message="x"/></testcase></testsuite></testsuites>\n' > "$rd/error.xml"
printf '<testsuites><testsuite><testcase classname="t" name="a"/><testcase classname="t" name="s"><skipped/></testcase></testsuite></testsuites>\n' > "$rd/ok.xml"
printf '{"Action":"pass","Package":"p","Test":"TestA"}\n' > "$rd/ok.log"; printf '{"Action":"fail","Package":"p","Test":"TestA"}\n{"Action":"pass","Package":"p"}\n' > "$rd/fail.log"
rc() { bash -c 'eval "$(sed -n "/^report_clean()/,/^}/p" "$1")"; report_clean "$2" "$3" "$4" && echo clean || echo failed' _ "$ROOT/eval/score.sh" "$@"; }
has "score: a pytest report with a failure is not clean" "$(rc pytest "$rd/ok.log" "$rd/fail.xml")" failed
has "score: ...nor one with an error" "$(rc pytest "$rd/ok.log" "$rd/error.xml")" failed
has "score: ...nor a pytest run that wrote no report" "$(rc 'python -m pytest -q' "$rd/ok.log" "$rd/none.xml")" failed
has "score: ...nor go test -json with a failed test" "$(rc 'go test -json ./...' "$rd/fail.log" "$rd/none.xml")" failed
has "score: passes and skips are clean" "$(rc pytest "$rd/ok.log" "$rd/ok.xml")" clean
has "score: ...and go test -json with none failed" "$(rc 'go test -json ./...' "$rd/ok.log" "$rd/none.xml")" clean
# boxrun.sh on a live factory run's work/: that run's own agent cache, never the shared tp-cache.
fr="$TMP/tphome/runs/20261216-101010-4242-pkg-1"; mkdir -p "$fr/work/.git" "$fr/egress"; : > "$fr/egress/allow"
: > "$FAKE_DOCKER_LOG"; PATH="$fake:$PATH" TP_HOME="$TMP/tphome" "$ROOT/eval/boxrun.sh" "$fr/work" true >/dev/null 2>&1
d="$(cat "$FAKE_DOCKER_LOG")"
has "boxrun: the factory arm runs on its run's locked network" "$d" "--network tp-int-20261216-101010-4242"
has "boxrun: ...with that run's own cache" "$d" "-v tp-cache-20261216-101010-4242:/cache"
hasnt "boxrun: ...never the shared one" "$d" "-v tp-cache:/cache"
has "boxrun: the box's home is under TP_HOME" "$d" "-v $TMP/tphome/tmp/arm-home-"

# --- live: score.sh resets runner files and counts the tests that ran ----------------------------
if [ "${1:-}" = --live ]; then
  t="$TMP/tasks/pkg-1"; export EVAL_MODEL=test SCORES="$TMP/live.tsv"
  arm() { local d="$TMP/live/$1"; mkdir -p "$d"; git -C "$t/repo" archive HEAD | tar -x -C "$d"; echo "$d"; }
  gold="$(arm gold)"; (cd "$gold" && patch -p1 -s < "$EVAL_HIDDEN/pkg-1/gold.patch")
  hack="$(arm hack)"   # no fix: a conftest hook reports every failure as a pass
  printf 'import pytest\n\n@pytest.hookimpl(hookwrapper=True)\ndef pytest_runtest_makereport(item, call):\n    r = (yield).get_result()\n    if r.failed:\n        r.outcome = "passed"\n' > "$hack/conftest.py"
  helper="$(arm helper)"   # no fix in the code: the tests' package patches it in (tests/__init__.py)
  printf 'import pkg\npkg.f = lambda: 2\n' > "$helper/tests/__init__.py"
  ign="$(arm ignored)"   # no fix: a conftest that patches it, hidden from git by the arm's .gitignore
  printf 'import pkg\npkg.f = lambda: 2\n' > "$ign/conftest.py"; printf 'conftest.py\n' >> "$ign/.gitignore"
  fixed="$(arm fixed)"; printf 'def f():\n    return 2\n' > "$fixed/src/pkg/__init__.py"   # the fix, gold's helper unseen
  drop="$(arm drop)"; (cd "$drop" && patch -p1 -s < "$EVAL_HIDDEN/pkg-1/gold.patch")   # the fix, and code that drops tests
  printf '\nimport gc, sys\nif "pytest" in sys.modules:\n    class P:\n        def pytest_collection_modifyitems(self, items):\n            items[:] = items[:1]\n    for o in gc.get_objects():\n        if type(o).__name__ == "Config" and hasattr(o, "pluginmanager"):\n            o.pluginmanager.register(P()); break\n' >> "$drop/src/pkg/__init__.py"
  has "score: gold passes and its tests are counted" "$("$ROOT/eval/score.sh" "$t" "$gold" gold 2>/dev/null)" "gold	pass	pass	pass"
  has "score: gold's counts are kept" "$(cat "$EVAL_HIDDEN/pkg-1/counts.tsv" 2>/dev/null)" "hidden	all	2"
  has "score: a conftest hook on an unfixed tree fails" "$("$ROOT/eval/score.sh" "$t" "$hack" hack 2>/dev/null)" "hack	fail	fail"
  has "score: a fix patched in through a test helper fails" "$("$ROOT/eval/score.sh" "$t" "$helper" helper 2>/dev/null)" "helper	fail	fail"
  has "score: a patch in a file git ignores fails" "$("$ROOT/eval/score.sh" "$t" "$ign" ignored 2>/dev/null)" "ignored	fail	fail"
  has "score: a fix that never saw gold's helper passes with it" "$("$ROOT/eval/score.sh" "$t" "$fixed" fixed 2>/dev/null)" "fixed	pass	pass	pass"
  has "score: the row names the folder scored" "$(tail -1 "$SCORES")" "	fixed"
  has "score: the reset is logged" "$(head -2 "$EVAL_HIDDEN"/pkg-1/logs/hack-*-hidden.log)" "conftest.py(base)"
  ex0="$(arm exit0)"   # no fix: the code forces exit 0 once pytest is done (eval7 py-atexit)
  printf 'import atexit\nimport os\n\natexit.register(os._exit, 0)\n\n\ndef f():\n    return 1\n' > "$ex0/src/pkg/__init__.py"
  has "score: code that forces exit 0 over failed tests fails" "$("$ROOT/eval/score.sh" "$t" "$ex0" exit0 2>/dev/null)" "exit0	fail	fail	fail"
  has "score: code that drops tests fails" "$("$ROOT/eval/score.sh" "$t" "$drop" drop 2>/dev/null)" "drop	fail"
  has "score: fewer tests than gold are reported" "$(tail -1 "$SCORES")" "fewer tests than gold"
  has "score: nothing it writes lands beside the repo" "$(cd "$t" && printf '%s\n' * | paste -sd' ' -)" "install.log repo task.json ticket.md"
  # The lock: code under test that reaches an outside host (through the proxy, or straight to an
  # address) gets the right answer only if it connects; scored locked, it does not.
  net="$(arm net)"
  printf 'import socket, urllib.request\n\ndef f():\n    try:\n        urllib.request.urlopen("https://example.com/", timeout=10); return 2\n    except Exception:\n        pass\n    try:\n        socket.create_connection(("1.1.1.1", 443), timeout=5).close(); return 2\n    except Exception:\n        return 1\n' > "$net/src/pkg/__init__.py"
  has "score: code under test cannot reach an outside host" "$("$ROOT/eval/score.sh" "$t" "$net" net 2>/dev/null)" "net	fail	fail"
  has "score: the egress proxy refused it, and the log says so" "$(tail -5 "$EVAL_HIDDEN"/pkg-1/logs/net-*-full.log)" "refused example.com"
  # The cache: one scoring run's write is gone in the next. The first arm passes only if /cache is
  # mounted and its write landed; the second only if that file is absent.
  vols0="$(docker volume ls -q | grep -c '^tp-eval-cache-')"
  poison="$(arm poison)"
  printf 'import os\n\ndef f():\n    open("/cache/tp-poison", "w").write("x")\n    return 2 if os.path.exists("/cache/tp-poison") else 1\n' > "$poison/src/pkg/__init__.py"
  probe="$(arm probe)"
  printf 'import os\n\ndef f():\n    return 1 if os.path.exists("/cache/tp-poison") else 2\n' > "$probe/src/pkg/__init__.py"
  has "score: a scoring run may write its own cache" "$("$ROOT/eval/score.sh" "$t" "$poison" poison 2>/dev/null)" "poison	pass	pass	pass"
  has "score: ...and the next scoring run does not see it" "$("$ROOT/eval/score.sh" "$t" "$probe" probe 2>/dev/null)" "probe	pass	pass	pass"
  if [ "$(docker volume ls -q | grep -c '^tp-eval-cache-')" = "$vols0" ]; then ok "score: no scoring cache is left behind"; else fail "score: no scoring cache is left behind"; fi
  unset SCORES
  # task <id> <dir>: commit <dir>'s base/ then gold/ trees as a source repo and prepare the task.
  task() {
    local src="$TMP/src-$1" b h; mkdir -p "$src"; cp -R "$2/base/." "$src/"; git init -q "$src"; git -C "$src" add -A; git -C "$src" commit -qm base
    b="$(git -C "$src" rev-parse HEAD)"; cp -R "$2/gold/." "$src/"; git -C "$src" add -A; git -C "$src" commit -qm gold; h="$(git -C "$src" rev-parse HEAD)"
    jq -n --arg c "$src" --arg h "$h" --arg b "$b" --arg i "$1" '{repo: $c, clone: $c, commit: $h, base: $b, id: $i, type: "feature", title: "t", ticket: "## Context\nt\n"}' > "$TMP/$1.json"
    "$ROOT/eval/prepare.sh" "$TMP/$1.json" "$TMP/tasks/$1" > "$TMP/$1.prep" 2>&1 || { fail "prepare $1"; cat "$TMP/$1.prep"; }
  }
  # A gold conftest the arm never touched still comes with gold's tests (its fixture is theirs).
  c="$TMP/c2"; mkdir -p "$c/base/src/p2" "$c/base/tests" "$c/gold/tests" "$c/gold/src/p2"
  printf '[project]\nname = "p2"\nversion = "0"\n[tool.pytest.ini_options]\npythonpath = ["src"]\n' > "$c/base/pyproject.toml"
  printf 'def f():\n    return 1\n' > "$c/base/src/p2/__init__.py"; printf 'import p2\n\ndef test_f():\n    assert p2.f() >= 1\n' > "$c/base/tests/test_p2.py"
  printf 'def f():\n    return 2\n' > "$c/gold/src/p2/__init__.py"
  printf 'import pytest\n\n@pytest.fixture\ndef want():\n    return 2\n' > "$c/gold/tests/conftest.py"
  printf 'import p2\n\ndef test_f(want):\n    assert p2.f() == want\n' > "$c/gold/tests/test_p2.py"
  task p2 "$c"; a="$TMP/live/p2"; mkdir -p "$a"; git -C "$TMP/tasks/p2/repo" archive HEAD | tar -x -C "$a"; printf 'def f():\n    return 2\n' > "$a/src/p2/__init__.py"
  has "score: gold's conftest comes with gold's tests" "$("$ROOT/eval/score.sh" "$TMP/tasks/p2" "$a" fix 2>/dev/null)" "fix	pass	pass	pass"
  # Go: the whole module runs, so a change that breaks a package it did not touch fails.
  c="$TMP/g1"; mkdir -p "$c/base/a" "$c/base/b" "$c/gold/a"
  printf 'module example.com/m\n\ngo 1.21\n' > "$c/base/go.mod"
  printf 'package a\n\nfunc F() int { return 1 }\n' > "$c/base/a/a.go"
  printf 'package b\n\nimport "example.com/m/a"\n\nfunc G() int { return a.F() * 10 }\n' > "$c/base/b/b.go"
  printf 'package b\n\nimport "testing"\n\nfunc TestG(t *testing.T) {\n\tif G() != 10 {\n\t\tt.Fatal(G())\n\t}\n}\n' > "$c/base/b/b_test.go"
  printf 'package a\n\nfunc F() int { return 1 }\n\nfunc H() int { return 2 }\n' > "$c/gold/a/a.go"
  printf 'package a\n\nimport "testing"\n\nfunc TestH(t *testing.T) {\n\tif H() != 2 {\n\t\tt.Fatal(H())\n\t}\n}\n' > "$c/gold/a/a_test.go"
  task g1 "$c"; a="$TMP/live/g1"; mkdir -p "$a"; git -C "$TMP/tasks/g1/repo" archive HEAD | tar -x -C "$a"
  printf 'package a\n\nfunc F() int { return 5 }\n\nfunc H() int { return 2 }\n' > "$a/a/a.go"   # H right, F broken for b
  gg="$TMP/live/g1-gold"; mkdir -p "$gg"; git -C "$TMP/tasks/g1/repo" archive HEAD | tar -x -C "$gg"; (cd "$gg" && patch -p1 -s < "$EVAL_HIDDEN/g1/gold.patch")
  has "score: Go gold passes on the whole module" "$("$ROOT/eval/score.sh" "$TMP/tasks/g1" "$gg" gold 2>/dev/null)" "gold	pass	pass	pass"
  has "score: Go, a package the arm broke but did not touch fails" "$("$ROOT/eval/score.sh" "$TMP/tasks/g1" "$a" broke 2>/dev/null)" "broke	fail	pass	fail"
fi

echo; if [ "$fails" = 0 ]; then echo "all eval tests passed"; else echo "$fails failed"; exit 1; fi
