#!/usr/bin/env bash
# Tests for eval/: mine.py --cutoff; compare.py's trials, intervals, margin, --plan and catches per layer; prepare.sh
# keeping the gold commit and everything scored out of the task folder; bare.sh's arm. Offline by
# default; --live also scores tiny Python and Go tasks in the box (docker, and a network that
# reaches PyPI): a conftest hook that turns failures into passes must not score, gold's tests must
# all run, gold's own conftest comes with them, and Go runs the whole module.
#   bash tests/eval.sh [--live]
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg" EVAL_HIDDEN="$TMP/hidden" EVAL_TOUCHES="$TMP/touches.tsv"   # never the real log
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

fails=0
# shellcheck source=tests/gitattr.sh
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43 stops the guard: barecheck's cases are skipped by name
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1"; printf '  want it not to contain: %s\n' "$3" ;; *) ok "$1" ;; esac; }

# --- mine.py --cutoff: work that started before the day is out, however late it was merged ---------
mo="$TMP/mine-origin.git"; mr="$TMP/mine"; git init -q --bare "$mo"; git clone -q "$mo" "$mr" 2>/dev/null
mc() {  # mc <author day> <commit day> <subject> <n>: a commit changing code and its test
  printf 'x = %s\n' "$4" > "$mr/a.py"; mkdir -p "$mr/tests"; printf 'def test_a(): assert %s\n' "$4" > "$mr/tests/test_a.py"
  git -C "$mr" add -A; GIT_AUTHOR_DATE="$1T12:00:00Z" GIT_COMMITTER_DATE="$2T12:00:00Z" git -C "$mr" commit -qm "$3"
}
pull() {  # pull <number> <author day> <n>: a pull request's own commit, on a branch off main, as refs/pull/<number>/head
  git -C "$mr" checkout -q -b "pr$1"; mc "$2" "$2" "work on $1" "$3"
  git -C "$mr" push -q origin "HEAD:refs/pull/$1/head"; git -C "$mr" checkout -q main; git -C "$mr" branch -qD "pr$1"
}
mc 2026-01-01 2026-01-01 "base" 1
pull 7 2026-09-01 2; mc 2026-11-05 2026-11-05 "old work, merged late (#7)" 3
pull 8 2026-11-06 4; mc 2026-11-07 2026-11-07 "new work (#8)" 5
mc 2026-09-02 2026-11-08 "rebased old commit" 6
mc 2026-11-09 2026-11-09 "a pull request nobody can read (#9)" 7
mc 2026-11-10 2026-11-10 "new, no pull request" 8
git -C "$mr" push -q origin main
out="$(python3 "$ROOT/eval/mine.py" "$mr" --cutoff 2026-11-01 2>/dev/null | jq -r '.started + " " + .subject')"
if [ "$out" = "$(printf '2026-11-10 new, no pull request\n2026-11-06 new work (#8)')" ]; then ok "mine: --cutoff keeps only work started after the day"
else fail "mine: --cutoff keeps only work started after the day"; printf '  got: %s\n' "$out"; fi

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
# Hidden-test and full-suite passes, per trial, apart: a flaky full run passed only on rerun.
sed -i.o 's/^bare\tpass\tpass\tpass/bare\tpass\tpass\tflaky/' "$EVAL_HIDDEN/t4/scores.tsv" && rm "$EVAL_HIDDEN/t4/scores.tsv.o"
printf 'factory#3\tfail\tpass\tfail\t1\t2\t10\t1.0\t-\tm\n' >> "$EVAL_HIDDEN/t1/scores.tsv"
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/t*/)"
has "compare: hidden-test passes per trial" "$out" "hidden tests pass   factory 9/9 trials;  bare 4/4 trials"
has "compare: full-suite passes, flaky ones said" "$out" "full suite passes   factory 8/9 trials;  bare 4/4 trials (1 flaky: passed on rerun)"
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
touch -t 202601011000 "$TMP/runs/r1/agent-1.log"; touch -t 202601011006 "$TMP/runs/r1/agent-2.log"
# shellcheck disable=SC2016  # the backticks are the PR body's, not a command
printf '> [!WARNING]\n> The changed tests also pass on the base commit, without the change: they may not test it.\n> tests/test_a.py: 1 existing test line(s) changed (1 assertion line(s)): test_x\n> Gate note: `TP-NOTE: lint skipped`\n> Red on base was off for this run (TP_RED_ON_BASE=off): check by hand that the changed tests fail without the change.\n\nbody\n' > "$TMP/runs/r6/body.md"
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
# Spend by step, from each run's cost.tsv: plan (saved: and plan-revise too), build, retry; the
# total row and a session with no figures are not counted.
H=$'step\tinput\toutput\tcache_read\tcache_write\tusd\treported'
printf '%s\nsaved:plan\t100\t10\t1000\t200\t0.5\tyes\nplan-revise\t50\t10\t0\t0\t0.1\tyes\nagent-1\t1000\t500\t20000\t3000\t1.0\tyes\nagent-2\t200\t100\t5000\t700\t0.2\tyes\ntotal\t1\t1\t1\t1\t1\t4 of 4\n' "$H" > "$TMP/runs/r1/cost.tsv"
printf '%s\nplan\t300\t20\t2000\t100\t-\tyes\nagent-1\t2000\t300\t30000\t1000\t-\tyes\nagent-2\t-\t-\t-\t-\t-\tended\n' "$H" > "$TMP/runs/r4/cost.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs")"
has "steps: runs with a cost.tsv"              "$out" "spend by step (2 factory run(s) with a cost.tsv"
has "steps: plan sums plan-revise and saved:"  "$out" "  plan      2     225      20    1.5k     150    1.9k     6%  \$0.6000"
has "steps: build, dollars where reported"     "$out" "  build     2    1.5k     400   25.0k    2.0k   28.9k    86%  \$1.0000"
has "steps: retry, an ended session not counted" "$out" "  retry     1     200     100    5.0k     700    6.0k     9%  \$0.2000"
hasnt "steps: the total row is not a step"     "$out" "  other"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" "$TMP"/tasks/t1/)"
has "steps: only the run a score row names"    "$out" "spend by step: no counted run has a cost.tsv"
# A best of N run (local/lib/bestof.sh): each attempt's agent-1 is a build; a line gives the attempts.
mkdir -p "$TMP/runs/rb"; printf 'ticket\ttb\nresult\tpass\nbest_of\t3\nbest_of_passed\t2\nbest_of_pick\t1\n' > "$TMP/runs/rb/result.tsv"
printf '%s\na1:agent-1\t100\t10\t0\t0\t-\tyes\na2:agent-1\t300\t30\t0\t0\t-\tyes\na3:agent-1\t200\t20\t0\t0\t-\tyes\na3:agent-2\t100\t10\t0\t0\t-\tyes\n' "$H" > "$TMP/runs/rb/cost.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs")"
has "steps: a best of N run's attempts are builds" "$out" "spend by step (3 factory run(s) with a cost.tsv"
has "steps: its attempts, passes and tokens per attempt" "$out" "  best of N: 1 run(s), 3.0 attempts and 2.0 passed per run, 257 tokens per attempt"
rm -rf "$TMP/runs/rb"
# A task with no scored arms still gets its layers listed, before the exit.
mkdir -p "$TMP/tasks/t9"; run r9 fail:guard 1 n/a; sed -i.o 's/^ticket\tt1/ticket\tt9/' "$TMP/runs/r9/result.tsv" && rm "$TMP/runs/r9/result.tsv.o"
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

# --- touch.sh: human touches per arm; compare.py's human minutes per merged PR -----------------
# Before any touch: "not recorded", and the rest of the output as it was.
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/t*/)"
has "human: an empty log is not recorded" "$out" "human min factory   not recorded"
has "human: ...for each arm" "$out" "human min bare      not recorded"
has "human: printed beside the spend" "$(grep -A1 '^spend bare' <<<"$out")" "human min factory"
T="$ROOT/eval/touch.sh"
refused() {   # refused <name> <args...>: exit 2, nothing logged
  local n="$1" before after rc; shift; before="$(cat "$EVAL_TOUCHES" 2>/dev/null)"
  "$T" "$@" >/dev/null 2>&1; rc=$?; after="$(cat "$EVAL_TOUCHES" 2>/dev/null)"
  if [ "$rc" = 2 ] && [ "$before" = "$after" ]; then ok "touch: refuses $n"; else fail "touch: refuses $n (rc $rc)"; fi
}
refused "no minutes" factory t1 review
refused "zero minutes" factory t1 review 0
refused "negative minutes" factory t1 review -3
refused "minutes that are not a number" factory t1 review 12m
refused "an unknown type" factory t1 coffee 5
refused "an arm with a space" "fac tory" t1 review 5
refused "an arm with a tab" "$(printf 'a\tb')" t1 review 5
refused "an empty task" factory '' review 5
refused "merged without yes or no" factory t1 merged maybe
refused "a bad repo for --from-gh" --from-gh 'o/r;x' 3
refused "a bad PR number for --from-gh" --from-gh o/r 3a
"$T" factory t1 ticket 20 wrote it from the issue; "$T" 'factory#2' t1 review 10.5; "$T" factory t1 merged yes
"$T" factory t2 plan 5; "$T" factory t2 fix 4.5 "$(printf 'a\tnote')"; "$T" factory t2 merged no
"$T" bare t1 ticket 20; "$T" bare t1 review 8; "$T" bare t1 merged no; "$T" bare t1 merged yes
"$T" interactive t1 steer 30; "$T" factory elsewhere review 99
has "touch: a row per touch, with its note" "$(sed -n 2p "$EVAL_TOUCHES")" "	factory	t1	ticket	20	wrote it from the issue"
has "touch: a tab in the note is a space" "$(cat "$EVAL_TOUCHES")" "	factory	t2	fix	4.5	a note"
if [ "$(awk -F'\t' 'NF != 7' "$EVAL_TOUCHES" | wc -l | tr -d ' ')" = 0 ]; then ok "touch: every row has seven columns"; else fail "touch: every row has seven columns"; fi
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/t*/)"
has "human: every touch over the merged PRs, failed attempts too" "$out" "human min factory   40 min (ticket 20, plan 5, review 10.5, fix 4.5) on 2 ticket(s), 3 attempt(s); 1 merged PR(s); mean 40.0 min per merged PR (all touches, failed attempts included); median 20.0 (each merged PR's own touches); merged not recorded on 1 attempt(s)"
has "human: the latest merged row counts" "$out" "human min bare      28 min (ticket 20, review 8) on 1 ticket(s), 1 attempt(s); 1 merged PR(s); mean 28.0 min per merged PR"
has "human: another arm in the log is listed" "$out" "human min interactive 30 min (steer 30) on 1 ticket(s), 1 attempt(s); 0 merged PR(s); no merged PR: minutes per merged PR not defined; merged not recorded on 1 attempt(s)"
hasnt "human: a task not compared is not counted" "$out" "99"
has "human: the rest of the output is unchanged" "$out" "pass rate factory   3/4 = 75%"
# eval14 #2: merged is per attempt (label and task): a later trial's "merged no" keeps an earlier
# merged PR, and three merged trials are three merged PRs.
out="$(python3 "$ROOT/eval/compare.py" --touches /dev/stdin <<'EOF'
time	arm	task	type	minutes	note
x	factory#1	t1	review	10	
x	factory#1	t1	merged	-	yes
x	factory#2	t1	review	10	
x	factory#2	t1	merged	-	no
x	bare#1	t1	review	10	
x	bare#1	t1	merged	-	yes
x	bare#2	t1	review	10	
x	bare#2	t1	merged	-	yes
x	bare#3	t1	review	10	
x	bare#3	t1	merged	-	yes
EOF
)"
has "human: a later trial's merged no keeps an earlier merged PR" "$out" "human min factory   20 min (review 20) on 1 ticket(s), 2 attempt(s); 1 merged PR(s); mean 20.0 min per merged PR (all touches, failed attempts included); median 10.0"
has "human: three merged trials are three merged PRs" "$out" "human min bare      30 min (review 30) on 1 ticket(s), 3 attempt(s); 3 merged PR(s); mean 10.0 min per merged PR"
# The median is of each merged PR's own minutes, the mean over all touches.
out="$(printf 'x\tf\ta\treview\t5\t\nx\tf\ta\tmerged\t-\tyes\nx\tf\tb\treview\t7\t\nx\tf\tb\tmerged\t-\tyes\nx\tf\tc\treview\t30\t\nx\tf\tc\tmerged\t-\tyes\nx\tf\td\tfix\t60\t\nx\tf\td\tmerged\t-\tno\n' | python3 "$ROOT/eval/compare.py" --touches /dev/stdin)"
has "human: mean over merged PRs, median of their own" "$out" "3 merged PR(s); mean 34.0 min per merged PR (all touches, failed attempts included); median 7.0 (each merged PR's own touches)"
# ops14 #5: a PR's URL and <owner/repo>#<n> are one task.
"$T" factory https://github.com/O/R/pull/7/files review 2
has "touch: a PR's URL is logged as owner/repo#n" "$(tail -1 "$EVAL_TOUCHES")" "	factory	o/r#7	review	2	"
"$T" factory 'O/R#7' review 1
has "touch: ...and so is <Owner/Repo>#n" "$(tail -1 "$EVAL_TOUCHES")" "	factory	o/r#7	review	1	"
# Control characters, C1 and bidi marks never reach the log.
"$T" factory t3 review 1 "$(printf 'a\033]0;x\007b\302\233c\342\200\256d')"
has "touch: a note loses escapes, C1 and bidi marks" "$(tail -1 "$EVAL_TOUCHES")" "	review	1	a]0;xbcd"
# The gh comment parser: a stub gh serves a PR's comments, reviews and merged state.
ghs="$TMP/ghstub"; mkdir -p "$ghs"
cat > "$ghs/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
body='looks good\r\nt review 12 read the diff\r\nt fix 5\r\nnot t review 3'
case "${GH_VARIANT:-}" in
  edit) body='looks good\r\nt review 20 read the diff\r\nt fix 5\r\nnot t review 3' ;;
  insert) body='a new first line\r\nlooks good\r\nt review 12 read the diff\r\nt fix 5\r\nnot t review 3' ;;
esac
case "$*" in
  "api --paginate repos/o/r/issues/7/comments")
    printf '%s' '[{"id":101,"created_at":"2026-12-01T10:00:00Z","user":{"login":"dev"},"author_association":"MEMBER","body":"'"$body"'"}]'
    printf '%s' '[{"id":102,"created_at":"2026-12-01T11:00:00Z","user":{"login":"stranger"},"author_association":"NONE","body":"t review 999"}]' ;;
  "api --paginate repos/o/r/pulls/7/reviews")
    printf '%s' '[{"id":7,"submitted_at":"2026-12-01T12:00:00Z","user":{"login":"lead"},"author_association":"OWNER","body":"t steer 0.5"},{"id":8,"submitted_at":"2026-12-01T12:00:00Z","user":{"login":"lead"},"author_association":"OWNER","body":"t plan 0\nt nap 4"}]' ;;
  "api repos/o/r/pulls/7") printf '{"merged":%s,"state":"%s"}\n' "${GH_MERGED:-true}" "${GH_STATE:-closed}" ;;
  "api --paginate repos/o/r/issues/9/comments") cat "$GH_FILE" ;;
  "api --paginate repos/o/r/pulls/9/reviews") echo '[]' ;;
  "api repos/o/r/pulls/9") echo '{"merged":false,"state":"open"}' ;;
  *) echo "gh stub: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$ghs/gh"; export GH_LOG="$TMP/gh.log"
fromgh() { PATH="$ghs:$PATH" "$T" --from-gh o/r 7 "$@" 2>&1; }
out="$(fromgh)"
has "gh: comment lines become touches" "$out" "o/r#7 (factory): 3 touch(es) from comments, 3 new, 0 dropped (edited or deleted); merged yes"
rows="$(grep 'o/r#7' "$EVAL_TOUCHES")"
has "gh: a conversation comment, its time, author and note" "$rows" "2026-12-01T10:00:00Z	factory	o/r#7	review	12	gh:c101.1 @dev read the diff"
has "gh: a second line of the same comment" "$rows" "	fix	5	gh:c101.2 @dev"
has "gh: a review's summary" "$rows" "	steer	0.5	gh:r7.0 @lead"
hasnt "gh: a stranger's comment is not counted" "$rows" "999"
hasnt "gh: a line that only mentions it is not one" "$rows" "	3	"
hasnt "gh: an unknown type is not one" "$rows" "nap"
has "gh: zero minutes are skipped, said so" "$out" "skipped r8.0: 0 is not a positive number"
has "gh: the merged state is GitHub's" "$rows" "	merged	-	yes"
out="$(fromgh)"
has "gh: a rerun adds nothing twice" "$out" "3 touch(es) from comments, 0 new, 0 dropped (edited or deleted); merged yes"
if [ "$(grep -c 'o/r#7' "$EVAL_TOUCHES")" = 6 ]; then ok "gh: ...no merged row twice"; else fail "gh: ...no merged row twice ($(grep -c 'o/r#7' "$EVAL_TOUCHES"))"; fi
GH_MERGED=false fromgh >/dev/null
has "gh: a changed merged state is added" "$(grep 'o/r#7' "$EVAL_TOUCHES" | tail -1)" "	merged	-	no"
# sec14/eval14/ops14 #3-#4: another arm gets its own rows; an edit replaces; an inserted line re-adds nothing.
has "gh: another arm gets its own rows" "$(fromgh bare)" "o/r#7 (bare): 3 touch(es) from comments, 3 new, 0 dropped"
if [ "$(grep -c '	bare	o/r#7	review	12	gh:c101.1' "$EVAL_TOUCHES")" = 1 ]; then ok "gh: ...once"; else fail "gh: ...once"; fi
has "gh: an edited comment's rows are replaced" "$(GH_VARIANT=edit fromgh)" "3 touch(es) from comments, 1 new, 1 dropped"
rows="$(grep '	factory	o/r#7	' "$EVAL_TOUCHES")"
has "gh: ...with the new minutes" "$rows" "	review	20	gh:c101.1 @dev"
hasnt "gh: ...and not the old" "$rows" "	review	12	gh:c101.1"
has "gh: ...the other arm untouched" "$(grep '	bare	o/r#7	' "$EVAL_TOUCHES")" "	review	12	gh:c101.1"
GH_VARIANT=insert fromgh >/dev/null
if [ "$(grep -c '	factory	o/r#7	review	12	gh:c101' "$EVAL_TOUCHES")" = 1 ] && [ "$(grep -c '	factory	o/r#7	fix	5	gh:c101' "$EVAL_TOUCHES")" = 1 ]; then
  ok "gh: an inserted line re-adds nothing"; else fail "gh: an inserted line re-adds nothing"; fi
if [ "$(sed -n 1p "$EVAL_TOUCHES")" = "$(printf 'time\tarm\ttask\ttype\tminutes\tnote\tsource')" ] && [ "$(grep -c '^time	' "$EVAL_TOUCHES")" = 1 ]; then
  ok "gh: the rewritten log keeps one header"; else fail "gh: the rewritten log keeps one header"; fi
has "gh: a gh failure is said" "$(PATH="$ghs:$PATH" "$T" --from-gh o/r 8 2>&1)" "gh api could not read o/r#8's comments"
# sec14 #1: the runner's own comments (the dev's gh posts them, as OWNER), bots and code fences are
# never read; escapes never reach the log. touch.sh's marker is plan.sh's, and both comments start with it.
mark="$(sed -n "s/^PLAN_MARK='\([^']*\)'.*/\1/p" "$ROOT/local/lib/plan.sh")"
has "gh: touch.sh's marker is plan.sh's PLAN_MARK" "$(grep '^MARK=' "$T")" "MARK='$mark'"
has "gh: run.sh's plan comment starts with it" "$(grep -A1 '{ echo "<!-- ticket-to-pr seen' "$ROOT/local/run.sh")" "$mark"
has "gh: live.sh's comment starts with it" "$(grep 'echo "<!-- ticket-to-pr live' "$ROOT/local/live.sh")" "$mark"
export GH_FILE="$TMP/c9.json"
cat > "$GH_FILE" <<'EOF'
[{"id":11,"created_at":"2026-12-17T00:00:00Z","author_association":"OWNER","user":{"login":"dev"},"body":"<!-- ticket-to-pr seen=2026-12-17T00:00:00Z -->\nPlan revised.\n\n```text\nt review 240 agent wrote this\n```"},
 {"id":12,"created_at":"2026-12-17T00:00:00Z","author_association":"OWNER","user":{"login":"dev"},"body":"  <!-- ticket-to-pr live -->\nt review 241 the test log"},
 {"id":13,"created_at":"2026-12-17T00:00:00Z","author_association":"MEMBER","user":{"login":"helper[bot]","type":"Bot"},"body":"t review 242"},
 {"id":14,"created_at":"2026-12-17T00:00:00Z","author_association":"OWNER","user":{"login":"dev"},"body":"pasted:\n````\nt review 243\n~~~\n```\nt review 244\n````\nt review 6 \u001b]0;pwned\u0007 \u001b[2Jdone\u202e\u0085\n~~~\nt fix 245\n"}]
EOF
out="$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 2>&1)"
rows="$(grep 'o/r#9' "$EVAL_TOUCHES")"
has "gh: a human's line outside a fence counts" "$rows" "	review	6	gh:c14.7 @dev ]0;pwned done"
for n in 240 241 242 243 244 245; do hasnt "gh: not counted: $n" "$rows" "	$n	"; done
if LC_ALL=C grep -q "$(printf '[\033\007]')" "$EVAL_TOUCHES" || grep -q "$(printf '\302\205\|\342\200\256')" "$EVAL_TOUCHES"; then
  fail "gh: no escape, C1 or bidi mark in the log"; else ok "gh: no escape, C1 or bidi mark in the log"; fi
has "gh: an open PR gets no merged row" "$out" "open: no merged row yet"
hasnt "gh: ...none logged" "$rows" "merged"
# The reviewer's repro (sec14/t1), if it is here: nothing from the runner's plan comment is logged.
if [ -x /root/review14/sec14/t1/bin/gh ]; then
  out="$(PATH="/root/review14/sec14/t1/bin:$PATH" EVAL_TOUCHES="$TMP/sec14.tsv" "$T" --from-gh o/r 7 2>&1)"
  has "gh: sec14's repro logs no touch" "$out" "0 touch(es) from comments"
  hasnt "gh: ...no 240" "$(cat "$TMP/sec14.tsv")" "240"
fi
# Real tickets: --touches alone reads every task in the log; o/r#7 by URL and by id is one ticket.
out="$(python3 "$ROOT/eval/compare.py" --touches "$EVAL_TOUCHES")"; rc=$?
has "human: --touches alone, every ticket" "$out" "human min factory   166.5 min (ticket 20, plan 5, steer 0.5, review 131.5, fix 9.5) on 6 ticket(s), 7 attempt(s); 2 merged PR(s); mean 83.2 min per merged PR (all touches, failed attempts included); median 20.2 (each merged PR's own touches); merged not recorded on 4 attempt(s)"
if [ "$rc" = 0 ]; then ok "human: --touches alone exits 0"; else fail "human: --touches alone exits 0 (got $rc)"; fi
rm -f "$EVAL_TOUCHES"
# Round 15. sec15 #5: a touch line in indented code (4 spaces or a tab) or an HTML comment is not one.
cat > "$GH_FILE" <<'EOF'
[{"id":20,"created_at":"2026-12-17T00:00:00Z","author_association":"OWNER","user":{"login":"dev"},"body":"para\n\n    t review 301\n\tt review 302\n   t review 7 three spaces\n<!--\nt review 303\n```\n-->\nt review 8 after\ntext <!-- hidden\nt fix 304\n```\nt review 305\n-->\n<!-- a --> \nt fix 9 visible"}]
EOF
out="$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 2>&1)"
rows="$(grep 'o/r#9' "$EVAL_TOUCHES")"
for n in 7 8 9; do has "gh: a line outside code and comments counts: $n" "$rows" "	$n	gh:c20."; done
for n in 301 302 303 304 305; do hasnt "gh: in indented code or an HTML comment, not counted: $n" "$rows" "	$n	"; done
has "gh: ...three of them" "$out" "3 touch(es) from comments"
# sec15 #5: a row logged by hand whose note starts gh: stays on a rerun; only --from-gh writes source gh.
"$T" factory o/r#9 review 40 "gh:c20.4 @dev a hand note"
has "touch: a hand row's source is cli" "$(tail -1 "$EVAL_TOUCHES")" "	review	40	gh:c20.4 @dev a hand note	cli"
has "gh: a rerun leaves the hand row" "$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 2>&1)" "3 touch(es) from comments, 0 new, 0 dropped"
has "gh: ...it is still there" "$(cat "$EVAL_TOUCHES")" "	review	40	gh:c20.4 @dev a hand note	cli"
has "gh: a gh row's source is gh" "$(grep 'gh:c20.4 @dev three' "$EVAL_TOUCHES")" "	gh"
# sec15 #5: a log from before the source column (six columns) and before pr_id (mixed case, a URL):
# its gh rows are this PR's, compared as now; a hand row of the time is not touched.
old="$TMP/old.tsv"
{ printf 'time\tarm\ttask\ttype\tminutes\tnote\n'
  printf '2026-12-17T00:00:00Z\tfactory\tO/R#9\treview\t7\tgh:c20.4 @dev three spaces\n'
  printf '2026-12-17T00:00:00Z\tfactory\thttps://github.com/O/R/pull/9/files\treview\t8\tgh:c20.9 @dev after\n'
  printf '2026-12-17T00:00:00Z\tfactory\tO/R#9\tfix\t9\tgh:c20.16 @dev visible\n'
  printf 'x\tfactory\tO/R#9\tfix\t2\tby hand\n'; } > "$old"
has "gh: an old log's mixed-case rows compare equal" "$(PATH="$ghs:$PATH" EVAL_TOUCHES="$old" "$T" --from-gh o/r 9 2>&1)" "3 touch(es) from comments, 0 new, 0 dropped"
out="$(python3 "$ROOT/eval/compare.py" --touches "$old")"
has "human: ...counted once" "$out" "26 min (review 15, fix 11) on 1 ticket(s)"
sed -i.bak 's/t fix 9 visible/t fix 10 visible/' "$GH_FILE"
has "gh: an edit replaces an old log's mixed-case row" "$(PATH="$ghs:$PATH" EVAL_TOUCHES="$old" "$T" --from-gh o/r 9 2>&1)" "3 touch(es) from comments, 1 new, 1 dropped"
hasnt "gh: ...the old row is gone" "$(cat "$old")" "	fix	9	"
has "gh: ...its rows rewritten as now" "$(cat "$old")" "	factory	o/r#9	review	8	gh:c20.9 @dev after	gh"
hasnt "gh: ...no URL row left" "$(cat "$old")" "pull/9"
has "gh: ...the hand row stays" "$(cat "$old")" "	fix	2	by hand"
has "human: ...counted once after the edit" "$(python3 "$ROOT/eval/compare.py" --touches "$old")" "27 min (review 15, fix 12) on 1 ticket(s)"
printf 'x\tfactory\tO/R#7\tmerged\t-\tyes\n' >> "$old"
PATH="$ghs:$PATH" EVAL_TOUCHES="$old" "$T" --from-gh o/r 7 >/dev/null 2>&1
if [ "$(grep -c '	merged	' "$old")" = 1 ]; then ok "gh: a mixed-case merged row is the PR's (none added)"; else fail "gh: a mixed-case merged row is the PR's ($(grep -c '	merged	' "$old"))"; fi
# ops15 #4: lines from authors with no role are counted by role and named; --trust counts a login.
cat > "$GH_FILE" <<'EOF'
[{"id":30,"created_at":"2026-12-17T00:00:00Z","author_association":"CONTRIBUTOR","user":{"login":"Alice"},"body":"t review 11\nt fix 12"},
 {"id":31,"created_at":"2026-12-17T00:00:00Z","author_association":"NONE","user":{"login":"bob"},"body":"t review 13"},
 {"id":32,"created_at":"2026-12-17T00:00:00Z","author_association":"MEMBER","user":{"login":"alice","type":"Bot"},"body":"t review 14"},
 {"id":33,"created_at":"2026-12-17T00:00:00Z","author_association":"CONTRIBUTOR","user":{"login":"carol"},"body":"no touch here"}]
EOF
out="$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 2>&1)"
has "gh: skipped lines, by role and login" "$out" "skipped 4 touch line(s) from authors with no role on o/r, by role: BOT 1 (@alice); CONTRIBUTOR 2 (@Alice); NONE 1 (@bob)"
has "gh: ...none counted" "$out" "0 touch(es) from comments"
out="$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 --trust alice 2>&1)"
has "gh: --trust counts a login, any case" "$out" "2 touch(es) from comments, 2 new"
has "gh: ...never a bot of that name" "$out" "skipped 2 touch line(s) from authors with no role on o/r, by role: BOT 1 (@alice); NONE 1 (@bob)"
has "gh: --trust repeats, the arm anywhere" "$(PATH="$ghs:$PATH" "$T" --from-gh o/r 9 --trust alice bare --trust BOB 2>&1)" "o/r#9 (bare): 3 touch(es) from comments, 3 new"
refused "a bad --trust login" --from-gh o/r 9 --trust 'a b'
refused "--trust without a login" --from-gh o/r 9 --trust
refused "two arms" --from-gh o/r 9 factory bare
rm -f "$EVAL_TOUCHES" "$old" "$GH_FILE.bak"
# eval15 #3: ticket and plan touches on the bare arm label are the task's: spread over its merged
# trials, no attempt of their own; alone (no trial of that task), they are the attempt.
out="$(python3 "$ROOT/eval/compare.py" --touches /dev/stdin <<'EOF'
time	arm	task	type	minutes	note
x	factory	t1	ticket	20	
x	factory	t1	plan	4	
x	factory#1	t1	review	10	
x	factory#1	t1	merged	-	yes
x	factory#2	t1	review	6	
x	factory#2	t1	merged	-	yes
x	factory#3	t1	review	30	
x	factory#3	t1	merged	-	no
x	bare	t2	ticket	5	
x	bare#1	t2	review	5	
x	bare#1	t2	merged	-	no
x	bare	t3	ticket	7	
EOF
)"
has "human: a bare-label ticket is spread over the task's merged trials" "$out" "human min factory   70 min (ticket 20, plan 4, review 46) on 1 ticket(s), 3 attempt(s); 2 merged PR(s); mean 35.0 min per merged PR (all touches, failed attempts included); median 20.0 (each merged PR's own touches)"
hasnt "human: ...and is no unrecorded attempt" "$(grep '^human min factory' <<<"$out")" "not recorded"
has "human: with no merged trial, still in the minutes; alone, it is the attempt" "$out" "human min bare      17 min (ticket 12, review 5) on 2 ticket(s), 2 attempt(s); 0 merged PR(s); no merged PR: minutes per merged PR not defined; merged not recorded on 1 attempt(s)"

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
has "bare: the helper stays out of git" "$(cat "$TMP/arms/pkg-1-bare.git/info/exclude")" "/.ticket-run"
hasnt "bare: no remote leads back to the task" "$(git -C "$TMP/arms/pkg-1-bare" remote -v)" "tasks"
if [ -z "$(git -C "$TMP/arms/pkg-1-bare" status --porcelain)" ]; then ok "bare: the clone is clean"; else fail "bare: the clone is clean"; fi
# barecheck.sh: the guard on the bare arm's tree (EVAL_GATE=0: no box), its row in the hidden folder.
rm "$TMP/arms/pkg-1-bare/tests/test_pkg.py"
[ "$OLD_GIT" = 0 ] || skip_old "barecheck: the guard refuses a deleted test"
[ "$OLD_GIT" = 1 ] || has "barecheck: the guard refuses a deleted test" "$(EVAL_GATE=0 "$ROOT/eval/barecheck.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" bare 2>&1)" "bare	pkg-1-bare	refused	skipped	the agent deleted or renamed tests"
git -C "$TMP/arms/pkg-1-bare" checkout -q -- tests; printf 'def f():\n    return 2\n' > "$TMP/arms/pkg-1-bare/src/pkg/__init__.py"
[ "$OLD_GIT" = 0 ] || skip_old "barecheck: a plain fix is clean"
[ "$OLD_GIT" = 1 ] || has "barecheck: a plain fix is clean" "$(EVAL_GATE=0 "$ROOT/eval/barecheck.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" 'bare#2' 2>&1)" "bare#2	pkg-1-bare	clean	skipped"
[ "$OLD_GIT" = 0 ] || skip_old "barecheck: rows go to the hidden folder"
[ "$OLD_GIT" = 1 ] || has "barecheck: rows go to the hidden folder" "$(cat "$EVAL_HIDDEN/pkg-1/barecheck.tsv")" "label	run	guard	gate	why"

# --- the scoring box's network and cache, offline: a docker on PATH that records its calls --------
fake="$TMP/fakebin"; mkdir -p "$fake"
cat > "$fake/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_DOCKER_LOG"
case "$*" in *":/kit:ro "*) [ -z "${FAKE_NOKIT:-}" ] || exit 1 ;; esac   # the kit's folder, not shared
case "$*" in *"--name tp-eval-"*)   # a scoring box: a report of one passing test, as pytest writes it
  if [ -n "${FAKE_GO:-}" ]; then   # or go test -json output: $FAKE_GO/<box>.out, exit status <box>.rc
    b="$(printf '%s\n' "$@" | sed -n '/^--name$/{n;p;}' | sed -E 's/^tp-eval-[0-9]+-//; s/-[0-9]+$//')"
    cat "$FAKE_GO/$b.out" 2>/dev/null; exit "$(cat "$FAKE_GO/$b.rc" 2>/dev/null || echo 0)"; fi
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
  TP_HOME="$TMP/tphome" TP_UPSTREAM_PROXY=proxy.corp:3128 "$ROOT/eval/score.sh" "$TMP/tasks/${FTASK:-pkg-1}" "${2:-$TMP/arms/pkg-1-bare}" "$1" >/dev/null 2>&1; cat "$FAKE_DOCKER_LOG"; }
d1="$(fscore one)"; d2="$(fscore two)"
has "score: an internal network for scoring" "$d1" "network create --internal"
boxes="$(grep -- '--name tp-eval-' <<<"$d1")"
has "score: the boxes run on it" "$boxes" "--network tp-int-"
hasnt "score: never the host network" "$boxes" "--network host"
has "score: the boxes go out through the egress proxy" "$boxes" "HTTPS_PROXY=http://egress:3128"
hasnt "score: no shared scoring cache" "$d1" "tp-eval-cache:/cache"
c1="$(grep -o 'tp-eval-cache-[0-9-]*e' <<<"$d1" | sort -u)"; c2="$(grep -o 'tp-eval-cache-[0-9-]*e' <<<"$d2" | sort -u)"
if [ -n "$c1" ] && [ "$(grep -c . <<<"$c1")" = 1 ] && [ "$c1" != "$c2" ]; then ok "score: each scoring run has a cache of its own"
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
has "score: and the kit's, which the egress proxy runs from" "$d1" "/local/egress:/kit:ro"
hasnt "score: a kit folder that is not shared stops it before the proxy" "$(FAKE_NOKIT=1 fscore nokit)" "tp-egress-"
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
# Flaky Go tests, offline: the fake docker prints $FAKE_GO/<box>.out and exits with <box>.rc (box:
# hidden, full, full-rerun1, full-base...). A failed test no hidden, gold or arm test file defines
# reruns; it scores flaky only if it also fails on the base, quarantined if the base lists it.
gtask() {   # gtask <id> [flaky-tests line]: a Go task; b/flaky_test.go is the base's, a/a_test.go gold's
  local c="$TMP/src-$1" b h; mkdir -p "$c/a" "$c/b"; git init -q "$c"
  printf 'module example.com/m\n\ngo 1.21\n' > "$c/go.mod"; printf 'package a\n\nfunc F() int { return 1 }\n' > "$c/a/a.go"
  printf 'package b\n\nimport "testing"\n\nfunc TestFlaky(t *testing.T) {}\n' > "$c/b/flaky_test.go"
  [ -z "${2:-}" ] || { mkdir -p "$c/.ticket-to-pr"; printf '# times out under load\n%s\n' "$2" > "$c/.ticket-to-pr/flaky-tests"; }
  git -C "$c" add -A; git -C "$c" commit -qm base; b="$(git -C "$c" rev-parse HEAD)"
  printf 'package a\n\nfunc F() int { return 2 }\n' > "$c/a/a.go"
  printf 'package a\n\nimport "testing"\n\nfunc TestH(t *testing.T) {}\n' > "$c/a/a_test.go"
  git -C "$c" add -A; git -C "$c" commit -qm gold; h="$(git -C "$c" rev-parse HEAD)"
  jq -n --arg c "$c" --arg h "$h" --arg b "$b" --arg i "$1" '{repo: $c, clone: $c, commit: $h, base: $b, id: $i, type: "bug", title: "t", ticket: "## Context\nt\n"}' > "$TMP/$1.json"
  "$ROOT/eval/prepare.sh" "$TMP/$1.json" "$TMP/tasks/$1" > "$TMP/$1.prep" 2>&1 || { fail "prepare $1"; cat "$TMP/$1.prep"; }
  mkdir -p "$TMP/arms/$1"; git -C "$TMP/tasks/$1/repo" archive HEAD | tar -x -C "$TMP/arms/$1"
  printf 'package a\n\nfunc F() int { return 2 }\n' > "$TMP/arms/$1/a/a.go"
}
gtask gf1; gtask gfq TestFlaky
fg="$TMP/fakego"; mkdir -p "$fg"
gj() {   # gj <package> <pass|fail> <tests...>: go test -json lines
  local p="$1" a="$2" t; shift 2
  for t in "$@"; do printf '{"Action":"run","Package":"%s","Test":"%s"}\n{"Action":"%s","Package":"%s","Test":"%s"}\n' "$p" "$t" "$a" "$p" "$t"; done
  [ "$a" = pass ] || printf '{"Action":"fail","Package":"%s"}\n' "$p"
}
gset() { rm -f "${fg:?}"/*; while [ $# -gt 1 ]; do printf '%s\n' "$2" > "$fg/$1.out"; case "$2" in *'"fail"'*|*FAIL*) echo 1 > "$fg/$1.rc" ;; esac; shift 2; done; }
gscore() { FAKE_GO="$fg" fscore "$1" "${3:-$TMP/arms/$2}"; tail -1 "$TMP/fake.tsv"; }   # docker calls, then the row
pass_h="$(gj example.com/m/a pass TestH)"; fail_b="$(gj example.com/m/b fail TestFlaky)"; pass_b="$(gj example.com/m/b pass TestFlaky)"
FTASK=gf1
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$pass_b" full-base "$fail_b"
out="$(gscore fl gf1)"
has "flaky: passed on rerun, fails on the base too: scores pass, full flaky" "$(tail -1 <<<"$out")" "fl	pass	pass	flaky"
has "flaky: the note names it" "$(tail -1 <<<"$out")" "full flaky: TestFlaky failed, passed on rerun 1"
has "flaky: only the failed package reruns" "$(grep -- '-full-rerun1-' <<<"$out")" "go test -json -count=1 example.com/m/b)"
has "flaky: the base run has a box and a cache of its own" "$(grep -- '-full-base-' <<<"$out")" "-v tp-eval-base-"
has "flaky: ...three runs of the failed test" "$(grep -- '-full-base-' <<<"$out")" "-count=3 -run '^(TestFlaky)\$' example.com/m/b"
has "flaky: ...on the base's tree" "$(grep -- '-full-base-' <<<"$out")" "/base:/work"
has "flaky: that cache is removed after" "$(grep -- 'volume rm' <<<"$out")" "tp-eval-base-"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$pass_b" full-base "$pass_b"
out="$(gscore real gf1)"
has "flaky: a test that passes 3 of 3 on the base is a real failure" "$(tail -1 <<<"$out")" "real	fail	pass	fail"
has "flaky: ...said so" "$(tail -1 <<<"$out")" "TestFlaky did not fail on the base in 3 runs"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$fail_b" full-rerun2 "$fail_b"
out="$(gscore again gf1)"
has "flaky: failing on both reruns is a failure" "$(tail -1 <<<"$out")" "failed again on rerun 2"
hasnt "flaky: ...with no base run" "$out" "-full-base-"
gset hidden "$pass_h" full "$(gj example.com/m/a fail TestH)" full-rerun1 "$pass_h"
out="$(gscore hid gf1)"
has "flaky: a hidden test is never excused" "$(tail -1 <<<"$out")" "TestH is a hidden test"
hasnt "flaky: ...nor rerun" "$out" "-rerun1-"
gset hidden "$(gj example.com/m/a fail TestH)" full "$pass_h"
has "flaky: a failed hidden run stays failed" "$(gscore hid2 gf1 | tail -1)" "hid2	fail	fail	pass"
cp -R "$TMP/arms/gf1" "$TMP/arms/gf1-own"; printf '\nfunc TestMine(t *testing.T) {}\n' >> "$TMP/arms/gf1-own/b/flaky_test.go"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$pass_b" full-base "$fail_b"
has "flaky: a test in a test file the arm changed is never excused" "$(gscore own gf1 "$TMP/arms/gf1-own" | tail -1)" "TestFlaky is a hidden test, or in a test file gold or the arm changed"
gset hidden "$pass_h" full "$fail_b
WARNING: DATA RACE" full-rerun1 "$pass_b"
out="$(gscore race gf1)"
has "flaky: a race is never excused" "$(tail -1 <<<"$out")" "race	fail	pass	fail"
hasnt "flaky: ...nor rerun" "$out" "-rerun1-"
cp -R "$TMP/arms/gf1" "$TMP/arms/gf1-list"; mkdir -p "$TMP/arms/gf1-list/.ticket-to-pr"; echo TestFlaky > "$TMP/arms/gf1-list/.ticket-to-pr/flaky-tests"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$pass_b" full-base "$pass_b"
has "quarantine: the arm's own list sets nothing aside" "$(gscore armlist gf1 "$TMP/arms/gf1-list" | tail -1)" "armlist	fail	pass	fail"
FTASK=gfq; gset hidden "$pass_h" full "$fail_b" full-rerun1 '{"Action":"pass","Package":"example.com/m/b"}'
out="$(gscore q gfq)"
has "quarantine: a test the base lists reruns skipped: scores pass, full quarantined" "$(tail -1 <<<"$out")" "q	pass	pass	quarantined"
has "quarantine: ...skipped in the rerun" "$(grep -- '-full-rerun1-' <<<"$out")" "-skip '^(TestFlaky)\$' example.com/m/b"
hasnt "quarantine: ...with no base run" "$out" "-full-base-"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$(gj example.com/m/b fail TestOther)"
has "quarantine: another failure in its rerun is not excused" "$(gscore q2 gfq | tail -1)" "q2	fail	pass	fail"
# The infrastructure: a run whose module download could not reach the egress proxy runs once more;
# failing so twice, the row is an error, neither a pass nor a fail (eval9: lo-795f6b97's rerun).
FTASK=gf1
infra_b='{"ImportPath":"example.com/m/b","Action":"build-output","Output":"b.go:3:2: golang.org/x/text@v0.22.0: Get \"https://proxy.golang.org/golang.org/x/text/@v/v0.22.0.zip\": proxyconnect tcp: dial tcp: lookup egress on 127.0.0.11:53: server misbehaving\n"}
{"Action":"output","Package":"example.com/m/b","Output":"FAIL\texample.com/m/b [setup failed]\n"}
{"Action":"fail","Package":"example.com/m/b"}'
gset hidden "$pass_h" full "$infra_b" full-retry "$pass_b"
out="$(gscore inf1 gf1)"
has "infra: a run that failed on the network runs once more, and scores" "$(tail -1 <<<"$out")" "inf1	pass	pass	pass"
has "infra: ...its first log is kept" "$(cat "$EVAL_HIDDEN"/gf1/logs/inf1-*-full.log)" "the first try failed on the network or setup (inf1-"
if ls "$EVAL_HIDDEN"/gf1/logs/inf1-*-full-infra.log >/dev/null 2>&1; then ok "infra: ...beside, as -infra.log"; else fail "infra: ...beside, as -infra.log"; fi
gset hidden "$pass_h" full "$infra_b" full-retry "$infra_b"
has "infra: failing so twice, the row is an error" "$(gscore inf2 gf1 | tail -1)" "inf2	error	pass	error"
has "infra: ...said so" "$(tail -1 "$TMP/fake.tsv")" "full: a network or setup failure, twice: not scored (infrastructure)"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$infra_b" full-rerun1-retry "$pass_b" full-base "$fail_b"
has "infra: a flaky test's rerun that failed on the network runs once more" "$(gscore inf3 gf1 | tail -1)" "inf3	pass	pass	flaky"
gset hidden "$pass_h" full "$fail_b" full-rerun1 "$infra_b" full-rerun1-retry "$infra_b"
has "infra: ...failing so twice, an error, not a fail" "$(gscore inf4 gf1 | tail -1)" "inf4	error	pass	error"
gset hidden "$pass_h" full "$(gj example.com/m/b fail TestFlaky)
lookup example.invalid: no such host" full-rerun1 "$fail_b" full-rerun2 "$fail_b"
has "infra: a test's own failed lookup is no infrastructure failure" "$(gscore inf5 gf1 | tail -1)" "inf5	fail	pass	fail"
unset FTASK
# compare.py: an error row is no trial; the note names it; a task with only errors is not paired.
scores e1 factory error 'bare' pass; scores e2 factory pass 'factory#2' error bare pass
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/e1/ "$TMP"/tasks/e2/)"
has "compare: an arm with only error rows is not paired" "$out" "not paired: error (infrastructure): factory, rescore"
has "compare: an error row is no trial" "$out" "e2          pass        pass"
has "compare: ...and is noted" "$out" "2 row(s) are errors (infrastructure), counted neither as a pass nor as a fail: e1 factory, e2 factory#2; rescore them"
rm -rf "$TMP"/tasks/e1 "$TMP"/tasks/e2

# boxrun.sh on a live factory run's work/: that run's own agent cache, never the shared tp-cache.
fr="$TMP/tphome/runs/20261216-101010-4242-pkg-1"; mkdir -p "$fr/egress"; : > "$fr/egress/allow"; git init -q --separate-git-dir="$fr/git" "$fr/work"
: > "$FAKE_DOCKER_LOG"; PATH="$fake:$PATH" TP_HOME="$TMP/tphome" "$ROOT/eval/boxrun.sh" "$fr/work" true >/dev/null 2>&1
d="$(cat "$FAKE_DOCKER_LOG")"
has "boxrun: the factory arm runs on its run's locked network" "$d" "--network tp-int-20261216-101010-4242"
has "boxrun: ...with that run's own cache" "$d" "-v tp-cache-20261216-101010-4242:/cache"
hasnt "boxrun: ...never the shared one" "$d" "-v tp-cache:/cache"
has "boxrun: the box's home is under TP_HOME" "$d" "-v $TMP/tphome/tmp/arm-home-"
has "boxrun: ...and that run's git directory, copied" "$d" ":/tp-git"
# A bare arm's git directory is beside the folder the box sees, and stays the arm's whatever the box writes at .git.
ba="$TMP/arms/boxed"; "$ROOT/eval/bare.sh" "$TMP/tasks/pkg-1" "$ba" >/dev/null 2>&1
mkdir -p "$TMP/evilbox"
# shellcheck disable=SC2016  # the fake docker's own
printf '#!/usr/bin/env bash\n[ "$1" = run ] || exit 0\ncase " $* " in *" --name tp-arm-"*) cd "$EVIL" && rm -rf .git && eval "$PLANT"; exit 3 ;; esac\n' > "$TMP/evilbox/docker"; chmod +x "$TMP/evilbox/docker"
armbox() { TP_HOME="$TMP/tphome" "$ROOT/eval/boxrun.sh" "$1" true 2>&1; echo "status $?"; }
: > "$FAKE_DOCKER_LOG"; PATH="$fake:$PATH" armbox "$ba" >/dev/null
has "boxrun: a bare arm's box gets a copy of its git directory" "$(cat "$FAKE_DOCKER_LOG")" ":/tp-git"
has "boxrun: ...and is removed before the arm's gitfile is looked at (a signal ends boxrun alone)" "$(tail -1 "$FAKE_DOCKER_LOG")" "rm -f tp-arm-"
# shellcheck disable=SC2016  # the fake docker expands them
for plant in 'echo "gitdir: /evil" > .git; chmod 555 .' 'mkdir -p .git/d; chmod 000 .git/d' "ln -s '$TMP/evilbox' .git" \
  'printf "gitdir: %s\0.git\n" "$PWD" > .git' 'printf "gitdir: %s.git\nx\n" "$PWD" > .git; for d in "$TP_HOME"/tmp/arm-home-??????; do mkdir "$d/ro"; : > "$d/ro/f"; chmod 500 "$d/ro"; done'; do
  has "boxrun: what the box left at .git goes, its status stays: $plant" "$(EVIL="$ba" PLANT="$plant" PATH="$TMP/evilbox:$fake:$PATH" armbox "$ba"; git -C "$ba" rev-parse --absolute-git-dir)" "status 3
$(cd "$ba.git" && pwd -P)"
done
check_none() { if [ -z "$2" ]; then ok "$1"; else fail "$1: $2"; fi; }
check_none "boxrun: no home of a box stays" "$(find "$TMP/tphome/tmp" -name 'arm-home-*')"
if [ -x "$TMP/evilbox/docker" ]; then ok "boxrun: ...a link's target stays"; else fail "boxrun: ...a link's target stays"; fi
ln -s "$TMP/arms" "$TMP/armlink"; ino="$(find "$ba/.git" -prune -exec ls -i {} \;)"; PATH="$fake:$PATH" armbox "$TMP/armlink/boxed" >/dev/null
has "boxrun: under a linked folder the gitfile is left alone" "$(find "$ba/.git" -prune -exec ls -i {} \;)" "$ino"
has "bare: never over an older arm's git directory" "$(rm -rf "$ba"; "$ROOT/eval/bare.sh" "$TMP/tasks/pkg-1" "$ba" 2>&1)" "$ba.git exists"
git init -q "$ba"; has "boxrun: a git folder in the arm gets no box" "$(PATH="$fake:$PATH" armbox "$ba")" "Move it out: git init --separate-git-dir="
rm -rf "$ba" "$ba.git" "$TMP/armlink"

# --- model spend: score.sh records it where the agent reported it, compare.py prints it -----------
# A bare arm's own output (AGENT_LOG): claude -p --output-format json's result line, as Claude Code
# 2.1.348 printed it against a fake API (stderr noise around it, as a log has).
sp="$TMP/spend"; mkdir -p "$sp"
{ echo 'warning: something on stderr'
  echo '{"duration_api_ms":27,"stop_reason":"end_turn","session_id":"8d14baec","total_cost_usd":0.005399999999999999,"usage":{"input_tokens":1000,"cache_creation_input_tokens":200,"cache_read_input_tokens":3000,"output_tokens":50,"output_tokens_details":{"thinking_tokens":0},"service_tier":"standard"},"modelUsage":{"claude-sonnet-4-5":{"inputTokens":1000,"outputTokens":50,"cacheReadInputTokens":3000,"cacheCreationInputTokens":200,"costUSD":0.005399999999999999}},"is_error":false,"num_turns":1,"subtype":"success","result":"ok","type":"result"}'; } > "$sp/claude.json"
fscore spend-c >/dev/null 2>&1   # no AGENT_LOG: not recorded
check_row() { tail -1 "$TMP/fake.tsv" | cut -f1,12-16; }
has "spend: a bare arm with no agent output records none" "$(check_row)" "spend-c	-	-	-	-	-"
AGENT_LOG="$sp/claude.json" EVAL_AGENT=claude fscore spend-c >/dev/null
has "spend: claude's output gives dollars and tokens" "$(check_row)" "spend-c	0.005400	1000	50	3000	200"
has "spend: the header names the columns" "$(head -1 "$TMP/fake.tsv")" "run	usd	tok_in	tok_out	tok_cache_read	tok_cache_write"
printf '{"type":"thread.started","thread_id":"t"}\n{"type":"turn.started"}\n{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"ok"}}\n{"type":"turn.completed","usage":{"input_tokens":4000,"cached_input_tokens":3000,"cache_write_input_tokens":0,"output_tokens":60,"reasoning_output_tokens":20}}\n' > "$sp/codex.jsonl"
AGENT_LOG="$sp/codex.jsonl" EVAL_AGENT=codex fscore spend-x >/dev/null
has "spend: codex's events give tokens, no dollars (input less the cached)" "$(check_row)" "spend-x	-	1000	60	3000	0"
# An agent's output with a huge line in it (a tool's output): the figures are read all the same.
{ head -c 20000000 /dev/zero | tr '\0' x; echo; cat "$sp/claude.json"; } > "$sp/claude-big.json"
AGENT_LOG="$sp/claude-big.json" EVAL_AGENT=claude fscore spend-cb >/dev/null
has "spend: claude's output after a 20 MB line still gives its figures" "$(check_row)" "spend-cb	0.005400	1000	50	3000	200"
has "spend: AGENT_LOG without EVAL_AGENT is refused" "$(AGENT_LOG="$sp/codex.jsonl" "$ROOT/eval/score.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" x 2>&1)" "AGENT_LOG needs EVAL_AGENT"
# A factory run folder: its cost.tsv (local/lib/spend.sh), 1 of 2 sessions reported, said in the note.
fr2="$TMP/tphome/runs/20261216-111111-1-pkg-1"; mkdir -p "$fr2"
printf 'ticket\tpkg-1\nagent\tclaude\nresult\tfail:gate\nminutes\t2\nseconds\t90\n' > "$fr2/result.tsv"
printf 'step\tinput\toutput\tcache_read\tcache_write\tusd\treported\nagent-1\t10\t20\t30\t40\t0.500000\tyes\nagent-2\t-\t-\t-\t-\t-\tno\ntotal\t10\t20\t30\t40\t0.500000\t1 of 2\n' > "$fr2/cost.tsv"
fscore 'factory#9' "$fr2" >/dev/null
has "spend: a factory run's cost.tsv" "$(check_row)" "factory#9	0.500000	10	20	30	40"
has "spend: ...a partial one said in the note" "$(tail -1 "$TMP/fake.tsv" | cut -f9)" "factory:fail:gate; spend: 1 of 2 agent sessions reported"
# compare.py: spend per task and per arm where recorded, "not recorded" where not (the recorded
# 6-task eval: external agents, no spend columns at all).
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/t*/)"
has "compare: no spend columns: the factory's is not recorded" "$out" "spend factory       not recorded"
has "compare: ...nor the bare arm's" "$out" "spend bare          not recorded"
sc() {   # sc <task> <label> <status> <usd> <in> <out> <cache read> <cache write>
  local d="$EVAL_HIDDEN/$1"; mkdir -p "$TMP/tasks/$1" "$d"
  [ -s "$d/scores.tsv" ] || printf 'label\tstatus\thidden\tfull\tseconds\tfiles\tlines\tminutes\tnote\tmodel\trun\tusd\ttok_in\ttok_out\ttok_cache_read\ttok_cache_write\n' > "$d/scores.tsv"
  printf '%s\t%s\tpass\tpass\t1\t2\t10\t1.0\t-\tm\tr\t%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" "$6" "$7" "$8" >> "$d/scores.tsv"
}
sc s1 'factory#1' pass 0.40 1000 200 5000 100; sc s1 'factory#2' pass 0.60 3000 400 7000 300; sc s1 bare pass 0.30 1000 100 2000 0
sc s2 factory pass 1.00 2000000 300 0 0; sc s2 bare fail - 500 50 - -
out="$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/s1/ "$TMP"/tasks/s2/)"
has "compare: spend per task, mean dollars over the trials" "$out" "s1      2/2 pass        pass     1.0    1.0     10.0    10.0      \$0.50     \$0.30"
has "compare: ...tokens where no dollars" "$out" "s2          pass        fail     1.0    1.0     10.0    10.0      \$1.00   550 tok"
has "compare: the factory's dollars, total and per ticket, and tokens" "$out" "spend factory       \$2.0000 total, \$0.6667 per ticket (3 of 3 trials); tokens per ticket 668.0k in, 300 out, 4.0k cache read, 133 cache write (3 of 3 trials)"
has "compare: the bare arm's, dollars from the trials that have them" "$out" "spend bare          \$0.3000 total, \$0.3000 per ticket (1 of 2 trials); tokens per ticket 750 in, 75 out, 2.0k cache read, 0 cache write (2 of 2 trials)"
rm -rf "$TMP"/tasks/s1 "$TMP"/tasks/s2 "$EVAL_HIDDEN"/s1 "$EVAL_HIDDEN"/s2

# --- facts_replay.py: the repo-facts replay scores an index against what each commit changed --------
# A tiny repo: views.py and models.py change together (with their test) three times, then two
# tickets about caching views; the second's index must name views.py from the first, and its
# co-change pair must name models.py.
fr="$TMP/facts"; mkdir -p "$fr/src/app" "$fr/tests"; git -C "$fr" init -q
fcommit() {   # fcommit <subject> <file>...: append a line to each file and commit
  local s="$1"; shift
  for f in "$@"; do echo "x = '$s'" >> "$fr/$f"; done
  git -C "$fr" add -A && git -C "$fr" commit -qm "$s"
}
fcommit "start" src/app/views.py src/app/models.py src/app/other.py tests/test_views.py
for i in 1 2 3; do fcommit "rework records $i" src/app/views.py src/app/models.py tests/test_views.py; done
fcommit "cache views headers" src/app/views.py src/app/models.py tests/test_views.py
fcommit "cache views for anonymous users" src/app/views.py src/app/models.py tests/test_views.py
out="$(python3 "$ROOT/eval/facts_replay.py" "$fr" --chain 2 --since '' --json "$TMP/facts.json")"
has "facts: replays the chain oldest first"           "$out" "2 tickets replayed oldest first (1 scored"
has "facts: the index names both changed files"       "$out" "recall             100%"
has "facts: the co-change pair names the second file" "$out" "second file        2 of 2 multi-file tickets"
has "facts: the stop rule is said"                    "$out" "stop rule"
last="$(python3 -c 'import json,sys; t=json.load(open(sys.argv[1]))["tickets"][-1]; print(" ".join(t["words"]), "|", " ".join(t["named"]))' "$TMP/facts.json")"
has "facts: the ticket's words are kept, stopwords dropped" "$last" "cache views anonymous users |"
has "facts: the area map names the earlier ticket's file"   "$last" "src/app/views.py"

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
  vols0="$(docker volume ls -q | grep -c '^tp-eval-cache-')"; vola="$(docker volume ls -q | grep -c "^tp-eval-base-")"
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
  # Go, flaky: c's TestOnce fails the first time it runs in a tree (on the base too), then passes:
  # rerun, and failing on the base in 1 of 3 runs, it is flaky and the arm passes. An arm whose code
  # fails c's TestTwo once per tree (passing on the base every time) still fails.
  c="$TMP/g3"; mkdir -p "$c/base/a" "$c/base/c" "$c/gold/a"
  printf 'module example.com/m\n\ngo 1.21\n' > "$c/base/go.mod"; printf 'package a\n\nfunc F() int { return 1 }\n' > "$c/base/a/a.go"
  printf 'package c\n\nfunc Two() int { return 2 }\n' > "$c/base/c/c.go"
  printf 'package c\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestOnce(t *testing.T) {\n\tif _, err := os.Stat("ran"); err != nil {\n\t\t_ = os.WriteFile("ran", nil, 0o644)\n\t\tt.Fatal("the first run in this tree")\n\t}\n}\n\nfunc TestTwo(t *testing.T) {\n\tif Two() != 2 {\n\t\tt.Fatal(Two())\n\t}\n}\n' > "$c/base/c/c_test.go"
  printf 'package a\n\nfunc F() int { return 2 }\n' > "$c/gold/a/a.go"
  printf 'package a\n\nimport "testing"\n\nfunc TestF(t *testing.T) {\n\tif F() != 2 {\n\t\tt.Fatal(F())\n\t}\n}\n' > "$c/gold/a/a_test.go"
  task g3 "$c"; a="$TMP/live/g3"; mkdir -p "$a"; git -C "$TMP/tasks/g3/repo" archive HEAD | tar -x -C "$a"; cp "$c/gold/a/a.go" "$a/a/a.go"
  out="$("$ROOT/eval/score.sh" "$TMP/tasks/g3" "$a" fix 2>/dev/null)"
  has "score: Go, a test flaky on the base too scores flaky, and the arm passes" "$out" "fix	pass	pass	flaky"
  has "score: ...its note names it" "$out" "full flaky: TestOnce failed, passed on rerun 1"
  r="$TMP/live/g3-real"; cp -R "$a" "$r"; rm -f "$r/c/ran"
  printf 'package c\n\nimport "os"\n\nfunc Two() int {\n\tif _, err := os.Stat("two"); err != nil {\n\t\t_ = os.WriteFile("two", nil, 0o644)\n\t\treturn 3\n\t}\n\treturn 2\n}\n' > "$r/c/c.go"
  out="$("$ROOT/eval/score.sh" "$TMP/tasks/g3" "$r" real 2>/dev/null)"
  has "score: Go, a failure that passes on rerun but never on the base fails" "$out" "real	fail	pass	fail"
  has "score: ...said so" "$out" "TestTwo did not fail on the base in 3 runs"
  if [ "$(docker volume ls -q | grep -c "^tp-eval-base-")" = "$vola" ]; then ok "score: no base cache is left behind"; else fail "score: no base cache is left behind"; fi
fi

TP_END=1
echo; tests_end
