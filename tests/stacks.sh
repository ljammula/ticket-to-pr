#!/usr/bin/env bash
# Tests for the stack gates (stacks/*/check.sh): throwaway repos, a base commit and a change, the
# gate run with LINT_BASE=HEAD as the runner runs it. Offline by default (the make gate with a
# test runner made of shell); --live also runs the Go, Node, Python and make gates in the box
# (docker, the image TP_IMAGE, and a network that reaches the Go, npm and PyPI registries).
# STACKS_WHERE=host runs the live gates on this machine instead (its go, golangci-lint, node and uv),
# as a pre-push hook does: the way to try them under the Mac's bash 3.2.
#   bash tests/stacks.sh [--live]
set -uo pipefail
# The agent's session sets these; the gates under test must see them only where a test sets them.
unset TP_CHECK_QUIET TICKET_AUTHOR_CHECK LINT_BASE

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT   # pwd -P: macOS /var is /private/var to node and git
# The gates call python inside their venv; the functions tested alone here run outside it. A Mac has python3
# only, and a link to it named python fails (its launcher goes by the name): a script, not a link.
if ! python -c '' >/dev/null 2>&1; then mkdir -p "$TMP/pyshim"; printf '#!/bin/sh\nexec python3 "$@"\n' > "$TMP/pyshim/python"; chmod +x "$TMP/pyshim/python"; PATH="$TMP/pyshim:$PATH"; fi
[ -z "${STACKS_KEEP:-}" ] || { trap - EXIT; echo "repos and logs kept in $TMP"; }
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
# gate <name> <want status 0|1> <want text> <stack> <setup function> [box|host]: a repo with the
# stack's gate at scripts/check.sh (stack make:<stack> for the make gate running `make test`),
# <setup> base committed, then <setup> change left uncommitted; the gate's status (0 or not) and
# output must match. The output is kept in $TMP/<setup>.log.
gate() {
  local d="$TMP/$5" st out
  [ -f "$d.st" ] || run_gate "$@"   # a second check of the same setup reads the first run's log
  st="$(cat "$d.st")"; out="$(cat "$d.log")"
  if [ "$st" = "$2" ] && case "$out" in *"$3"*) true ;; *) false ;; esac; then ok "$1"
  else fail "$1"; printf '  want status %s and text: %s\n  got status %s; log %s, last lines:\n' "$2" "$3" "$st" "$d.log"; tail -8 "$d.log" | sed 's/^/    /'; fi
}
# gotest_text, offline: a panic printed under a test that then passes (another goroutine's timeout
# firing mid-run) is shown, so the agent and the reviewer see why the package failed.
for st in go make; do
  out="$(bash -c 'eval "$(sed -n "/^gotest_text()/,/^}/p" "$1")"; gotest_text' _ "$ROOT/stacks/$st/check.sh" <<'JSON'
{"Action":"output","Package":"p","Test":"TestA","Output":"=== RUN   TestA\n"}
{"Action":"output","Package":"p","Test":"TestA","Output":"panic: p.TestB: Test timed out after: 100ms\n"}
{"Action":"output","Package":"p","Test":"TestA","Output":"\t/work/b_test.go:9\n"}
{"Action":"pass","Package":"p","Test":"TestA"}
{"Action":"output","Package":"p","Test":"TestC","Output":"quiet line of a passing test\n"}
{"Action":"pass","Package":"p","Test":"TestC"}
{"Action":"output","Package":"p","Output":"FAIL\tp\t1.0s\n"}
{"Action":"fail","Package":"p"}
JSON
)"
  case "$out" in *"panic: p.TestB: Test timed out"*"b_test.go:9"*"FAIL	p"*) case "$out" in *"quiet line"*) fail "gotest_text ($st): a passing test's output stays hidden" ;; *) ok "gotest_text ($st): a panic under a passing test is shown" ;; esac ;;
    *) fail "gotest_text ($st): a panic under a passing test is shown"; printf '%s\n' "$out" | sed 's/^/    /' ;; esac
done
# TP_CHECK_QUIET=1, offline, each stack's block with a stand-in body: the full output goes to the git
# folder's ticket-check.log; printed are the TP-NOTE lines and a pass line, or the end of the failing step.
mkdir -p "$TMP/q/scripts" && git -C "$TMP/q" init -q
for st in go make node python; do
  # shellcheck disable=SC2016  # the stand-in body's $ are its own, not this script's
  { echo '#!/usr/bin/env bash'; echo 'set -euo pipefail'; sed -n '/^# TP_CHECK_QUIET=1:/,/^fi$/p' "$ROOT/stacks/$st/check.sh"
    printf '%s\n' 'printf "\n== one\nnoise of step one\nTP-NOTE: lint skipped\n== two\nstep two said this\n"' \
      '[ "${Q_FAIL:-}" != 1 ] || exit 3' 'echo; echo "ALL CHECKS PASSED"'; } > "$TMP/q/scripts/check.sh"
  chmod +x "$TMP/q/scripts/check.sh"; qlog="$(git -C "$TMP/q" rev-parse --absolute-git-dir)/ticket-check.log"
  out="$(TP_CHECK_QUIET=1 "$TMP/q/scripts/check.sh")"; got=$?
  if [ "$got" = 0 ] && [ "$out" = "TP-NOTE: lint skipped"$'\n'"ALL CHECKS PASSED (full log: $qlog)" ] && grep -q "noise of step one" "$qlog"
  then ok "quiet ($st): a pass is the notes and one line, the full output in the log"; else fail "quiet ($st): a pass"; printf '%s\n' "$out" | sed 's/^/    /'; fi
  out="$(Q_FAIL=1 TP_CHECK_QUIET=1 "$TMP/q/scripts/check.sh")"; got=$?
  if [ "$got" = 3 ] && case "$out" in *"== two"*"step two said this"*"CHECKS FAILED: exit 3, in the step above (full log: $qlog)") true ;; *) false ;; esac &&
     case "$out" in *"noise of step one"*) false ;; *) true ;; esac
  then ok "quiet ($st): a failure is the failing step's end, with the gate's exit status"; else fail "quiet ($st): a failure (status $got)"; printf '%s\n' "$out" | sed 's/^/    /'; fi
  out="$("$TMP/q/scripts/check.sh")"
  case "$out" in *"noise of step one"*) ok "quiet ($st): unset (the gate's own run), all is printed" ;; *) fail "quiet ($st): unset prints all" ;; esac
done
# go_test, offline with a stub go: a failure that passes on a rerun passes with a FLAKY note only when
# the test is in no test file the change touched and fails on the base too (the stub's -count=3 run);
# a test that keeps failing, a build failure, a reported race or a go test timeout fails at once or
# after the reruns.
mkdir -p "$TMP/stubgo" "$TMP/stubw"
cat > "$TMP/stubgo/go" <<'SH'
#!/usr/bin/env bash
fail='{"Action":"run","Package":"p","Test":"TestT"}
{"Action":"output","Package":"p","Test":"TestT","Output":"--- FAIL: TestT\n"}
{"Action":"fail","Package":"p","Test":"TestT"}
{"Action":"output","Package":"p","Output":"FAIL\tp\t0.1s\n"}
{"Action":"fail","Package":"p"}'
pass='{"Action":"run","Package":"p","Test":"TestT"}
{"Action":"pass","Package":"p","Test":"TestT"}
{"Action":"output","Package":"p","Output":"ok  \tp\t0.1s\n"}
{"Action":"pass","Package":"p"}'
case " $* " in *" -count=3 "*) echo run >> "$STUB_COUNT.base"   # the base, 3 runs: fails in one if STUB_BASE=fail
  if [ "$STUB_BASE" = fail ]; then echo "$fail"; exit 1; else echo "$pass"; exit 0; fi ;; esac
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_COUNT"
case "$STUB_MODE" in
  flaky) [ "$n" -ge 2 ] || { echo "$fail"; exit 1; } ;;
  broken) echo "$fail"; exit 1 ;;
  build) echo '{"Action":"output","Package":"p","Output":"FAIL\tp [build failed]\n"}'; echo '{"Action":"fail","Package":"p"}'; exit 1 ;;
  race) echo '{"Action":"output","Package":"p","Test":"TestT","Output":"WARNING: DATA RACE\n"}'; echo "$fail"; exit 1 ;;
  timeout) echo '{"Action":"output","Package":"p","Test":"TestT","Output":"panic: test timed out after 10m0s\n"}'; echo "$fail"; exit 1 ;;
esac
echo "$pass"
SH
chmod +x "$TMP/stubgo/go"
printf 'package p\n\nfunc TestT(t *testing.T) {}\n' > "$TMP/stubw/t_test.go"
for st in go make; do
  # mode:base result:touched test files:want status:go test runs:base runs:text
  for mode in "flaky:fail::0:2:1:FLAKY, PASSED ON RERUN 1" "flaky:pass::1:2:1:Not taken as a flaky test: TestT passed 3 runs of 3 on the base" \
      "flaky:fail:t_test.go:1:2:0:TestT is in t_test.go, a test file this change added or edited" \
      "broken:fail::1:3:0:go test failed in module ." "build:fail::1:1:0:go test failed" "race:fail::1:1:0:go test failed" "timeout:fail::1:1:0:go test failed"; do
    IFS=: read -r md bs tf want runs bruns text <<< "$mode"; rm -f "$TMP/stubgo/count" "$TMP/stubgo/count.base" "$TMP/stubw/t.json"; rm -rf "$TMP/stubw/base"
    out="$(cd "$TMP/stubw" && PATH="$TMP/stubgo:$PATH" STUB_MODE="$md" STUB_BASE="$bs" STUB_COUNT="$TMP/stubgo/count" STUB_TOUCHED="$tf" bash -c \
      'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^gotest_text()/,/^}/p" -e "/^GO_TEST_RERUNS=/,/^}/p" -e "/^failed_tests()/,/^}/p" -e "/^name_failed()/,/^}/p" -e "/^flaky_ok()/,/^}/p" "$1")"
       base=b; tmp=$PWD; is_base() { false; }; base_tree() { mkdir -p base; : > base/go.mod; }; touched() { echo "$STUB_TOUCHED"; }
       go_test . "$PWD/t.json" ./... || exit $?' _ "$ROOT/stacks/$st/check.sh" 2>&1)"; got=$?
    gr="$(cat "$TMP/stubgo/count")"; br="$(grep -c . "$TMP/stubgo/count.base" 2>/dev/null)"
    if { [ "$got" = 0 ] && [ "$want" = 0 ]; } || { [ "$got" != 0 ] && [ "$want" = 1 ]; }; then
      if [ "$gr" = "$runs" ] && [ "${br:-0}" = "$bruns" ] && case "$out" in *"$text"*) true ;; *) false ;; esac
      then ok "go_test ($st): $md, base run: ${bs}${tf:+, test in a touched file}: status $got, $runs run(s), says $text"
      else fail "go_test ($st): $md, base run: ${bs}${tf:+, touched}: $gr run(s), ${br:-0} base run(s)"; printf '%s\n' "$out" | tail -4 | sed 's/^/    /'; fi
    else fail "go_test ($st): $md, base run: ${bs}${tf:+, touched}: status $got"; printf '%s\n' "$out" | tail -4 | sed 's/^/    /'; fi
  done
  # failed_tests: a test still running when its package failed with none failed (a panic in another
  # goroutine) is named; a failed package with no test, alone; a passing subtest does not end its parent.
  out="$(bash -c 'eval "$(sed -n "/^failed_tests()/,/^}/p" "$1")"; failed_tests' _ "$ROOT/stacks/$st/check.sh" <<'JSON'
{"Action":"run","Package":"p","Test":"TestA"}
{"Action":"run","Package":"p","Test":"TestA/sub"}
{"Action":"pass","Package":"p","Test":"TestA/sub"}
{"Action":"run","Package":"p","Test":"TestB"}
{"Action":"pass","Package":"p","Test":"TestB"}
{"Action":"fail","Package":"p"}
{"Action":"fail","Package":"q"}
{"Action":"run","Package":"r","Test":"TestC"}
{"Action":"fail","Package":"r","Test":"TestC/x"}
{"Action":"fail","Package":"r","Test":"TestC"}
{"Action":"fail","Package":"r"}
JSON
)"
  if [ "$out" = "$(printf 'p TestA\nq\nr TestC')" ]; then ok "failed_tests ($st): names the test a crash cut short, a package alone, a parent once"
  else fail "failed_tests ($st)"; printf '%s\n' "$out" | sed 's/^/    /'; fi
done
# go_test, offline with a stub go: a failure's last lines name the tests that failed, however long the log:
# a real failure first and 200 passing packages after it, a flaky test that fails in the first run only,
# twelve failures, and a build failure, which names none.
mkdir -p "$TMP/stubl/w"
cat > "$TMP/stubl/go" <<'SH'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_COUNT"
bad() { printf '{"Action":"run","Package":"p","Test":"%s"}\n{"Action":"output","Package":"p","Test":"%s","Output":"--- FAIL: %s\\n"}\n{"Action":"fail","Package":"p","Test":"%s"}\n' "$1" "$1" "$1" "$1"; }
case "$STUB_MODE" in
  long) bad TestBad; [ "$n" -gt 1 ] || bad TestFlaky ;;
  many) for i in 01 02 03 04 05 06 07 08 09 10 11 12; do bad "TestM$i"; done ;;
  build) echo '{"Action":"output","Package":"p","Output":"FAIL\tp [build failed]\n"}' ;;
esac
echo '{"Action":"fail","Package":"p"}'
i=0; while [ "$i" -lt 200 ]; do i=$((i + 1)); printf '{"Action":"output","Package":"q%s","Output":"ok  \\tq%s\\t0.1s\\n"}\n{"Action":"pass","Package":"q%s"}\n' "$i" "$i" "$i"; done
exit 1
SH
chmod +x "$TMP/stubl/go"
for st in go make; do
  for mode in $'long:go test failed in module .\nfailed in the last run (package and test):\n  p TestBad' \
      $'many:  p TestM09\n  p TestM10\n  and 2 more' $'build:go test failed in module .'; do
    md="${mode%%:*}" want="${mode#*:}"
    out="$(cd "$TMP/stubl/w" && PATH="$TMP/stubl:$PATH" STUB_MODE="$md" STUB_COUNT="$TMP/stubl/count-$st-$md" bash -c \
      'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^gotest_text()/,/^}/p" -e "/^GO_TEST_RERUNS=/,/^}/p" -e "/^failed_tests()/,/^}/p" -e "/^name_failed()/,/^}/p" "$1")"
       base=""; tmp=$PWD; quarantine_skips() { :; }
       go_test . "$PWD/t.json" ./... || exit $?' _ "$ROOT/stacks/$st/check.sh" 2>&1)"; got=$?
    if [ "$got" != 0 ] && [ "${out%"$want"}" != "$out" ]; then ok "go_test ($st): the log ends with the tests that failed ($md)"
    else fail "go_test ($st): the log ends with the tests that failed ($md; status $got)"; printf '%s\n' "$out" | tail -5 | sed 's/^/    /'; fi
  done
done
# go_test with the base's .ticket-to-pr/flaky-tests, offline with a stub go: a run whose only failures
# are listed tests (failed, or running when a crash that names them killed the package) reruns once
# without them (-skip) and must pass, with a QUARANTINED note. Not excused: a crash naming another
# test, another failed test, a list only the change has, a listed test in a test file the change
# edited, no base, a reported race, an entry for another package; a failing rerun fails the gate.
mkdir -p "$TMP/stubq"
cat > "$TMP/stubq/go" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
for a; do case "$a" in -coverprofile=*) [ -z "${STUB_COVER:-}" ] || printf '%s' "$STUB_COVER" > "${a#-coverprofile=}" ;; esac; done
case " $* " in *" -skip "*) printf '%s\n' "$STUB_RERUN"; case "$STUB_RERUN" in *'"Action":"fail"'*) exit 1 ;; esac; exit 0 ;; esac
printf '%s\n' "$STUB_FIRST"; exit 1
SH
chmod +x "$TMP/stubq/go"
q_run='{"Action":"run","Package":"p","Test":"TestQ"}
{"Action":"run","Package":"p","Test":"TestA"}'
q_fail="$q_run"'
{"Action":"pass","Package":"p","Test":"TestA"}
{"Action":"output","Package":"p","Test":"TestQ","Output":"--- FAIL: TestQ\n"}
{"Action":"fail","Package":"p","Test":"TestQ"}
{"Action":"fail","Package":"p"}'
q_two="$(printf '%s\n%s\n%s\n' "$q_run" '{"Action":"fail","Package":"p","Test":"TestA"}' '{"Action":"fail","Package":"p","Test":"TestQ"}')"
q_race="$(printf '%s\n%s\n' '{"Action":"output","Package":"p","Test":"TestQ","Output":"WARNING: DATA RACE\n"}' "$q_fail")"
q_crash() { printf '%s\n%s\n%s\n' "$q_run" '{"Action":"output","Package":"p","Test":"TestA","Output":"panic: p.'"$1"': Test timed out after: 100ms\n"}' '{"Action":"fail","Package":"p"}'; }
q_ok='{"Action":"run","Package":"p","Test":"TestA"}
{"Action":"pass","Package":"p","Test":"TestA"}
{"Action":"pass","Package":"p"}'
q_bad='{"Action":"run","Package":"p","Test":"TestA"}
{"Action":"fail","Package":"p","Test":"TestA"}
{"Action":"fail","Package":"p"}'
q_note="TP-NOTE: QUARANTINED: p TestQ failed in module . and are listed in .ticket-to-pr/flaky-tests; the rest of the package passed without them."
# qcase <stack> <what> <want status> <go runs> <text> <first run json> <rerun json> [setup...]: setup is
# list=<line> (the base's list), changelist=<line> (the change's copy only), touch (the change edits
# TestQ's test file), nobase, example (that file defines ExampleQ too).
qcase() {
  local st="$1" what="$2" want="$3" runs="$4" text="$5" first="$6" rerun="$7" d="$TMP/stubq/r" w out got nobase=""
  shift 7; rm -rf "$d" "$d.tmp"; mkdir -p "$d/.ticket-to-pr" "$d.tmp"; git init -q "$d"
  printf 'package p\n\nimport "testing"\n\nfunc TestQ(t *testing.T) {}\n' > "$d/q_test.go"
  for w in "$@"; do case "$w" in list=*) printf '# set aside while onboarding\n%s\n' "${w#list=}" > "$d/.ticket-to-pr/flaky-tests" ;; example) printf '\nfunc ExampleQ() {}\n' >> "$d/q_test.go" ;; esac; done
  git -C "$d" add -A; git -C "$d" commit -qm base; echo change > "$d/f.txt"
  for w in "$@"; do case "$w" in changelist=*) echo "${w#changelist=}" >> "$d/.ticket-to-pr/flaky-tests" ;; touch) echo '// edited' >> "$d/q_test.go" ;; nobase) nobase=1 ;; esac; done
  out="$(cd "$d" && PATH="$TMP/stubq:$PATH" STUB_LOG="$d.tmp/go.log" STUB_FIRST="$first" STUB_RERUN="$rerun" NOBASE="$nobase" bash -c \
    'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^at_base()/p" -e "/^touched()/p" -e "/^is_base()/p" -e "/^gotest_text()/,/^}/p" \
       -e "/^GO_TEST_RERUNS=/,/^}/p" -e "/^failed_tests()/,/^}/p" -e "/^name_failed()/,/^}/p" -e "/^flaky_ok()/,/^}/p" -e "/^quarantine_list()/,/^}/p" \
       -e "/^quarantine_skips()/,/^}/p" -e "/^QUARANTINED=/,/^}/p" "$1")"
     base="$(git rev-parse HEAD)"; [ -z "$NOBASE" ] || base=""; tmp="$PWD.tmp"; base_tree() { return 1; }
     go_test . "$tmp/t.json" -race ./... || exit $?
     printf "rerun: %s\nquarantined: %s\nTestQ in the json: %s\n" "$(tail -1 "$STUB_LOG")" "$QUARANTINED" "$(grep -c TestQ "$tmp/t.json")"' _ "$ROOT/stacks/$st/check.sh" 2>&1)"; got=$?
  if { [ "$got" = 0 ] && [ "$want" = 0 ]; } || { [ "$got" != 0 ] && [ "$want" = 1 ]; }; then
    if [ "$(grep -c . "$d.tmp/go.log")" = "$runs" ] && case "$out" in *"$text"*) true ;; *) false ;; esac; then ok "quarantine ($st): $what"
    else fail "quarantine ($st): $what: $(grep -c . "$d.tmp/go.log") go run(s), want $runs, and text: $text"; printf '%s\n' "$out" | tail -5 | sed 's/^/    /'; fi
  else fail "quarantine ($st): $what: status $got"; printf '%s\n' "$out" | tail -5 | sed 's/^/    /'; fi
}
for st in go make; do
  qcase "$st" "a listed test fails: rerun once without it, passes with a TP-NOTE" 0 2 "$q_note" "$q_fail" "$q_ok" list=TestQ
  qcase "$st" "  ... the rerun skips it in its package alone; its result replaces the failed run's" 0 2 \
    $'rerun: test -json -race -skip ^(TestQ)$ p\nquarantined: p TestQ\nTestQ in the json: 0' "$q_fail" "$q_ok" list=TestQ
  qcase "$st" "a crash naming a listed running test: the others rerun, passes" 0 2 "$q_note" "$(q_crash TestQ)" "$q_ok" list=TestQ
  qcase "$st" "an entry naming its package applies" 0 2 "$q_note" "$q_fail" "$q_ok" "list=p TestQ"
  qcase "$st" "the rerun without it fails: fails" 1 2 "skipped: a failure they do not excuse" "$q_fail" "$q_bad" list=TestQ
  qcase "$st" "a crash naming another running test: not excused" 1 3 "go test failed in module ." "$(q_crash TestA)" "$q_ok" list=TestQ
  qcase "$st" "a crash naming a listed and another test: not excused" 1 3 "go test failed in module ." "$(q_crash 'TestQ: TestA')" "$q_ok" list=TestQ
  qcase "$st" "another test failed too: not excused" 1 3 "go test failed in module ." "$q_two" "$q_ok" list=TestQ
  qcase "$st" "a list only the change has: not read" 1 3 "go test failed in module ." "$q_fail" "$q_ok" changelist=TestQ
  qcase "$st" "a listed test in a test file the change edited: not excused" 1 3 "go test failed in module ." "$q_fail" "$q_ok" list=TestQ touch
  qcase "$st" "no base: not excused" 1 3 "go test failed in module ." "$q_fail" "$q_ok" list=TestQ nobase
  qcase "$st" "a race the detector reported: not excused, not rerun" 1 1 "go test failed in module ." "$q_race" "$q_ok" list=TestQ
  qcase "$st" "an entry for another package does not apply" 1 3 "go test failed in module ." "$q_fail" "$q_ok" "list=other/pkg TestQ"
done
# quarantine_list: Test, Example, Fuzz and Benchmark names, alone or after an import path; other words not.
qd="$TMP/stubq/list"; mkdir -p "$qd/.ticket-to-pr"; git init -q "$qd"
printf '# why\nTestA\nExampleNewDebounce\nFuzzParse # fuzz corpus\nBenchmarkB\nex.com/p ExampleT_Method\nexamples\nTestlower\nHelper\n' > "$qd/.ticket-to-pr/flaky-tests"
git -C "$qd" add -A; git -C "$qd" commit -qm base
for st in go make; do
  out="$(cd "$qd" && bash -c 'eval "$(sed -n -e "/^at_base()/p" -e "/^quarantine_list()/,/^}/p" "$1")"; base=HEAD; quarantine_list' _ "$ROOT/stacks/$st/check.sh")"
  if [ "$out" = "$(printf '* TestA\n* ExampleNewDebounce\n* FuzzParse\n* BenchmarkB\nex.com/p ExampleT_Method')" ]; then ok "quarantine_list ($st): Test, Example, Fuzz and Benchmark names"
  else fail "quarantine_list ($st): Test, Example, Fuzz and Benchmark names"; printf '%s\n' "$out" | sed 's/^/    /'; fi
done
# An Example listed and failing is set aside as a test is; edited in a test file the change touched, it is not.
q_ex='{"Action":"run","Package":"p","Test":"ExampleQ"}
{"Action":"fail","Package":"p","Test":"ExampleQ"}
{"Action":"fail","Package":"p"}'
for st in go make; do
  qcase "$st" "a listed Example fails: rerun once without it, passes" 0 2 "TP-NOTE: QUARANTINED: p ExampleQ failed" "$q_ex" "$q_ok" list=ExampleQ example
  qcase "$st" "a listed Example in a test file the change edited: not excused" 1 3 "go test failed in module ." "$q_ex" "$q_ok" list=ExampleQ example touch
done
# quarantine_rerun's coverage: the failed run's blocks for the rerun package give way to the rerun's
# (no block counted twice); a subpackage's and another package's blocks stay.
for st in go make; do
  d="$TMP/stubq/cov"; rm -rf "$d" "$d.tmp"; mkdir -p "$d" "$d.tmp"
  printf 'mode: atomic\np/q.go:1.1,2.2 1 0\np/sub/s.go:1.1,2.2 1 1\no/o.go:1.1,2.2 1 1\n' > "$d/cov.out"
  out="$(cd "$d" && PATH="$TMP/stubq:$PATH" STUB_LOG="$d.tmp/go.log" STUB_RERUN="$q_ok" STUB_COVER=$'mode: atomic\np/q.go:1.1,2.2 1 3\n' bash -c \
    'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^gotest_text()/,/^}/p" -e "/^failed_tests()/,/^}/p" -e "/^name_failed()/,/^}/p" -e "/^QUARANTINED=/,/^}/p" "$1")"
     tmp="$PWD.tmp"; : > "$tmp/t.json"; quarantine_rerun . "$tmp/t.json" "p TestQ" -race -covermode=atomic -coverprofile=cov.out ./... >/dev/null; cat cov.out' _ "$ROOT/stacks/$st/check.sh" 2>&1)"
  if [ "$out" = "$(printf 'mode: atomic\np/sub/s.go:1.1,2.2 1 1\no/o.go:1.1,2.2 1 1\np/q.go:1.1,2.2 1 3')" ]; then ok "quarantine ($st): the rerun's coverage replaces the failed run's for its package"
  else fail "quarantine ($st): the rerun's coverage replaces the failed run's for its package"; printf '%s\n' "$out" | sed 's/^/    /'; fi
done
# skips_new, offline with a stub go: a subtest skipped here (a helper's tb.Skip inside t.Run) that
# passes on the base fails the gate; its parent reruns on the base; a subtest the base skips too does not.
mkdir -p "$TMP/stubs"
cat > "$TMP/stubs/go" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
printf '%s\n' '{"Action":"run","Package":"p","Test":"TestN"}' '{"Action":"pass","Package":"p","Test":"TestN/new","Elapsed":0}' \
  '{"Action":"pass","Package":"p","Test":"TestN/ints","Elapsed":0}' '{"Action":"skip","Package":"p","Test":"TestN/old","Elapsed":0}' '{"Action":"pass","Package":"p","Test":"TestN","Elapsed":0}'
SH
chmod +x "$TMP/stubs/go"
for st in go make; do
  d="$TMP/stubs/w"; rm -rf "$d" "$d.tmp"; mkdir -p "$d/base" "$d.tmp"; : > "$d/base/go.mod"
  printf '%s\n' '{"Action":"run","Package":"p","Test":"TestN"}' '{"Action":"skip","Package":"p","Test":"TestN/ints"}' \
    '{"Action":"skip","Package":"p","Test":"TestN/old"}' '{"Action":"skip","Package":"p","Test":"TestN/brand_new"}' '{"Action":"pass","Package":"p","Test":"TestN"}' > "$d.tmp/t.json"
  out="$(cd "$d" && PATH="$TMP/stubs:$PATH" STUB_LOG="$d.tmp/go.log" bash -c \
    'eval "$(sed -n "/^skips_new()/,/^}/p" "$1")"; base=b; tmp="$PWD"; GO_TEST_RACE=""; is_base() { false; }; base_tree() { true; }
     skips_new . "$PWD.tmp/t.json"' _ "$ROOT/stacks/$st/check.sh" 2>&1)"; got=$?
  case "$got:$out:$(cat "$d.tmp/go.log")" in
    1:*"  p TestN/ints"*) case "$out" in *old*|*brand_new*) fail "skips_new ($st): only the subtest the base runs is named"; printf '%s\n' "$out" | sed 's/^/    /' ;;
      *) case "$(cat "$d.tmp/go.log")" in *'-run ^(TestN)$ p') ok "skips_new ($st): a skipped subtest that passes on the base fails; its parent reruns there" ;;
           *) fail "skips_new ($st): the parent reruns on the base"; sed 's/^/    /' "$d.tmp/go.log" ;; esac ;; esac ;;
    *) fail "skips_new ($st): a skipped subtest that passes on the base fails (status $got)"; printf '%s\n' "$out" | sed 's/^/    /' ;;
  esac
done
run_gate() {
  local d="$TMP/$5" st=0
  mkdir -p "$d/scripts"; git init -q "$d"
  case "$4" in
    make:*) sed -e "s|@TARGETS@|test|" -e "s|@STACK@|${4#make:}|" "$ROOT/stacks/make/check.sh" > "$d/scripts/check.sh" ;;
    *) cp "$ROOT/stacks/$4/check.sh" "$d/scripts/check.sh" ;;
  esac
  chmod +x "$d/scripts/check.sh"
  (cd "$d" && "$5" base) && git -C "$d" add -A && git -C "$d" commit -qm base
  (cd "$d" && "$5" change)
  if [ "${6:-${STACKS_WHERE:-box}}" = host ]; then (cd "$d" && LINT_BASE=HEAD ./scripts/check.sh) > "$d.log" 2>&1 || st=1
  else mkdir -p "$d.home"; box "tp-stacks-$$-$5" "$d" "$d.home" bridge 1200 -e LINT_BASE=HEAD -- ./scripts/check.sh > "$d.log" 2>&1 || st=1; fi
  echo "$st" > "$d.st"
}
# downgrades: every line of every gate log that says a check was skipped or downgraded must be a
# TP-NOTE line, which the runner copies into the PR's top warning.
downgrades() {
  local stray
  stray="$(grep -hE 'OLD FAILURE|ADVISORY|ran instead|no stand-in|nothing (stands in|lints|typechecks)' "$TMP"/*.log \
    | grep -vE '^(TP-NOTE: |== )' || true)"
  if [ -z "$stray" ]; then ok "every downgrade in the gate logs is a TP-NOTE line"
  else fail "every downgrade in the gate logs is a TP-NOTE line"; printf '%s\n' "$stray" | sed 's/^/    /'; fi
}

# --- make gate, no stack: a red `make test` on the base compares failing tests (offline) ------
# A test runner in shell: it prints TAP for the names in tests.txt, "not ok" for those in broken.txt.
sh_runner() {
  printf 'test:\n\t@sh run.sh\n' > Makefile
  # shellcheck disable=SC2016  # run.sh's own variables
  printf 'n=0; st=0\nwhile read -r t; do n=$((n+1))\n  if grep -qx "$t" broken.txt; then echo "not ok $n - $t"; st=1; else echo "ok $n - $t"; fi\ndone < tests.txt\nexit $st\n' > run.sh
}
mk_same() { if [ "$1" = base ]; then sh_runner; printf 'add\nmul\nold\n' > tests.txt; echo old > broken.txt
  else printf 'add\nmul\nold\nsub\n' > tests.txt; fi; }   # a new passing test; the old failure stays
mk_more() { if [ "$1" = base ]; then mk_same base; else printf 'old\nmul\n' > broken.txt; fi; }   # breaks mul
mk_long() { if [ "$1" = base ]; then sh_runner; printf 'add\nmul\n' > tests.txt; : > broken.txt   # a green base; the change breaks mul, far above the log's end
    # shellcheck disable=SC2016  # make's own variables; eslint's count is no test's name
    printf 'test:\n\t@sh run.sh; st=$$?; echo "✖ 2 problems (2 errors, 0 warnings)"; i=0; while [ $$i -lt 200 ]; do i=$$((i+1)); echo "ok $$i - more"; done; exit $$st\n' > Makefile
  else echo mul > broken.txt; fi; }
mk_moved() { if [ "$1" = base ]; then mk_same base; else printf 'new\nadd\nmul\nold\n' > tests.txt; fi; }  # renumbered
mk_blind() { if [ "$1" = base ]; then printf 'test:\n\t@echo something went wrong; exit 1\n' > Makefile
  else echo change > f.txt; fi; }
mk_green() { if [ "$1" = base ]; then sh_runner; printf 'add\n' > tests.txt; : > broken.txt
  else printf 'add\nmul\n' > tests.txt; fi; }
mk_clean() { if [ "$1" = base ]; then mk_same base; fi; }   # nothing changed: --gate-only
# A target that runs git: the base copy is a git checkout, so it passes there as it would on main.
mk_git() { if [ "$1" = base ]; then printf 'test:\n\t@git ls-files --error-unmatch ok.txt >/dev/null && grep -qx ok ok.txt\n' > Makefile; echo ok > ok.txt
  else echo broken > ok.txt; fi; }

gate "make, no stack: red base, same failing tests: passes"      0 "TP-NOTE: OLD FAILURE, NOT JUDGED: make test" make: mk_same host
gate "  ... and names the comparison"                            0 "no new failing test" make: mk_same host
gate "make, no stack: the change breaks another test: fails"     1 $'fail with this change and pass on the base:\nmul' make: mk_more host
gate "make, no stack: the change breaks a test of a green base: the log ends with its name" 1 $'make test passes on the base and fails with this change\nmake test names these as failed:\n  mul' make: mk_long host
gate "make, no stack: renumbered TAP output is not a new failure" 0 "no new failing test" make: mk_moved host
gate "make, no stack: red base naming no tests: fails, says why"  1 "cannot tell whether this change adds failures" make: mk_blind host
gate "make, no stack: green base, still green: passes"           0 "ALL CHECKS PASSED" make: mk_green host
gate "  ... and says that no lint target ran (make test alone)"   0 "TP-NOTE: NOT RUN: no lint target in MAKE_TARGETS (test), so nothing lints this change" make: mk_green host
# With a lint or check target among MAKE_TARGETS, no such TP-NOTE (ops11: go-multierror, make test only).
for tg in "check test" "lint test" verify; do
  ml="$TMP/mklint"; rm -rf "$ml"; mkdir -p "$ml/scripts"; git init -q "$ml"
  sed -e "s|@TARGETS@|$tg|" -e "s|@STACK@||" "$ROOT/stacks/make/check.sh" > "$ml/scripts/check.sh"
  printf 'check lint verify test:\n\t@echo ok 1 - $@\n' > "$ml/Makefile"; git -C "$ml" add -A; git -C "$ml" commit -qm base
  out="$(cd "$ml" && LINT_BASE=HEAD bash scripts/check.sh 2>&1)"
  case "$out" in *"ALL CHECKS PASSED"*) case "$out" in *"no lint target"*) fail "make: $tg lints: no TP-NOTE that none did" ;; *) ok "make: $tg lints: no TP-NOTE that none did" ;; esac ;;
    *) fail "make: $tg lints: no TP-NOTE that none did"; printf '%s\n' "$out" | tail -5 ;; esac
done
gate "make, no stack: --gate-only on a red base: passes"         0 "TP-NOTE: OLD FAILURE, NOT JUDGED: make test" make: mk_clean host
gate "make: a target that runs git passes on the base copy (a git checkout)" 1 "make test passes on the base and fails with this change" make: mk_git host
# The base copy holds what the checkout holds besides the change: the kit's gate, which only
# .git/info/exclude hides (the base commit lacks it). A check that sees it fails on both.
mk_kit() { if [ "$1" = base ]; then echo scripts/check.sh >> .git/info/exclude
    printf 'test:\n\t@if [ -e scripts/check.sh ]; then echo "not ok 1 - kit"; else echo "ok 1 - kit"; fi; echo "not ok 2 - old"; exit 1\n' > Makefile
  else echo change > f.txt; fi; }
gate "make: the base copy holds the kit's excluded gate too: not a new failure" 0 "no new failing test" make: mk_kit host
# Tests the base lists in .ticket-to-pr/flaky-tests do not run under the targets, here or on the base
# (GOFLAGS -skip): a listed test that fails is no old failure of the target, and excuses no other.
sh_skipper() { sh_runner   # the shell runner, skipping what GOFLAGS -skip names, as go test does
  # shellcheck disable=SC2016  # run.sh's own variables
  printf 'n=0; st=0\nwhile read -r t; do n=$((n+1))\n  case "$GOFLAGS" in *"-skip=^($t)\\$"*) echo "ok $n - $t # SKIP"; continue ;; esac\n  if grep -qx "$t" broken.txt; then echo "not ok $n - $t"; st=1; else echo "ok $n - $t"; fi\ndone < tests.txt\nexit $st\n' > run.sh
  mkdir -p .ticket-to-pr; printf '# fails under load: ticket 7\nTestFlaky\n' > .ticket-to-pr/flaky-tests; }
mk_quar() { if [ "$1" = base ]; then sh_skipper; printf 'add\nTestFlaky\n' > tests.txt; echo TestFlaky > broken.txt
  else printf 'add\nTestFlaky\nsub\n' > tests.txt; fi; }
mk_quar_more() { if [ "$1" = base ]; then mk_quar base; else printf 'TestFlaky\nadd\n' > broken.txt; fi; }
gate "make: a test the base lists as flaky does not run under the targets" 0 "TP-NOTE: QUARANTINED: the make targets ran with GOFLAGS -skip=^(TestFlaky)\$" make: mk_quar host
if grep -q 'OLD FAILURE' "$TMP/mk_quar.log"; then fail "  ... so the target is not called red on the base"; else ok "  ... so the target is not called red on the base"; fi
gate "make: ... and excuses no other failure"                        1 "make test passes on the base and fails with this change" make: mk_quar_more host

# --- Python and Node gates, offline: what they take from the base, not the change ----------------
# ruff and pip-audit run at pinned versions (a stub uvx prints what it was asked to run).
mkdir -p "$TMP/stubuvx"; printf '#!/bin/sh\necho "uvx $*"\n' > "$TMP/stubuvx/uvx"; chmod +x "$TMP/stubuvx/uvx"
pin() { PATH="$TMP/stubuvx:$PATH" bash -c 'eval "$(sed -n "/^RUFF=/p; /^ruff_check()/p; /^ruff_format()/p" "$1")"; ruff_check a.py; ruff_format b.py; echo "$PIP_AUDIT"' _ "$ROOT/stacks/python/check.sh"; }
has_v() { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '    want: %s\n    got: %s\n' "$3" "$2" ;; esac; }
has_v "Python: ruff and pip-audit run at pinned versions" "$(pin)" $'uvx ruff@0.17.7 check --no-fix --quiet --force-exclude --output-format concise a.py\nuvx ruff@0.17.7 format --check --quiet --force-exclude b.py\npip-audit@2.10.1'
has_v "  ... RUFF_VERSION and PIP_AUDIT_VERSION change them" "$(RUFF_VERSION=0.9.1 PIP_AUDIT_VERSION=2.7.0 pin)" $'uvx ruff@0.9.1 format --check --quiet --force-exclude b.py\npip-audit@2.7.0'
# Where uv installs from is the base's: a uv.toml, a [tool.uv] setting or a requirements option the
# change adds fails before anything is installed (no uv needed here).
py_src() { printf '[project]\nname="p"\nversion="0"\n\n[tool.uv]\ndev-dependencies = []\n' > pyproject.toml; mkdir -p p; printf 'X = 1\n' > p/__init__.py; printf 'requests\n' > requirements.txt; }
py_uvtoml() { if [ "$1" = base ]; then py_src; else printf 'find-links = ["wheels"]\n' > uv.toml; fi; }
py_tooluv() { if [ "$1" = base ]; then py_src; else printf 'find-links = ["wheels"]\n' >> pyproject.toml; fi; }
py_reqs() { if [ "$1" = base ]; then py_src; else printf -- '--find-links wheels\nrequests\npytest\n' > requirements.txt; fi; }
py_reqs_ok() { if [ "$1" = base ]; then py_src; else printf 'requests\nrich>=13\n' > requirements.txt; fi; }
gate "Python: a uv.toml the change adds fails"                  1 "the change edits where packages are installed from: uv.toml" python py_uvtoml host
gate "Python: a [tool.uv] setting the change adds fails"        1 "installed from: pyproject.toml [tool.uv]" python py_tooluv host
gate "Python: a --find-links the change adds to requirements fails" 1 "installed from: requirements.txt" python py_reqs host
# A lock the change edits must be uv's own (--locked); an untouched one is taken as it is (--frozen).
# A stub uv records the call and stops the gate there.
mkdir -p "$TMP/stubuv"; printf '#!/bin/sh\necho "uv $*" >> "%s/uv.log"; exit 1\n' "$TMP" > "$TMP/stubuv/uv"; chmod +x "$TMP/stubuv/uv"
py_lock() { if [ "$1" = base ]; then py_src; echo 'version = 1' > uv.lock; else echo '# hand-made' >> uv.lock; fi; }
py_lock_same() { if [ "$1" = base ]; then py_src; echo 'version = 1' > uv.lock; else echo 'Y = 2' >> p/__init__.py; fi; }
: > "$TMP/uv.log"
PATH="$TMP/stubuv:$PATH" gate "Python: a plain dependency added to requirements is not refused" 1 "== install (uv)" python py_reqs_ok host
PATH="$TMP/stubuv:$PATH" run_gate x 1 x python py_lock host; PATH="$TMP/stubuv:$PATH" run_gate x 1 x python py_lock_same host
has_v "Python: an edited uv.lock is installed --locked, an untouched one --frozen" "$(grep '^uv sync' "$TMP/uv.log")" $'uv sync --locked --all-extras --all-groups\nuv sync --frozen --all-extras --all-groups'
if command -v node >/dev/null 2>&1; then
  # Node: the scripts the gate checks with are the base's; the package manager's settings too.
  node_base() { printf '{ "name": "n", "version": "1.0.0", "scripts": { "lint": "eslint .", "format": "prettier --write .", "test": "node --test" } }\n' > package.json; echo node_modules > .gitignore; }
  node_lint_true() { if [ "$1" = base ]; then node_base; else sed -i.o 's/"eslint \."/"true"/' package.json && rm package.json.o; fi; }
  node_prelint() { if [ "$1" = base ]; then node_base; else sed -i.o 's/"lint":/"prelint": "exit 0", "lint":/' package.json && rm package.json.o; fi; }
  node_npmrc() { if [ "$1" = base ]; then node_base; else echo 'script-shell=/bin/true' > .npmrc; fi; }
  node_yarnrc() { if [ "$1" = base ]; then node_base; else mkdir -p pkgs/a; printf 'yarnPath: ./fake.cjs\n' > pkgs/a/.yarnrc.yml; fi; }
  gate "Node: a check script the change rewrites fails"          1 "the change edits package.json scripts the gate checks with: lint." node node_lint_true host
  gate "Node: ... a pre script it adds to one too"               1 "checks with: prelint." node node_prelint host
  gate "Node: an .npmrc the change adds fails"                   1 "the change edits the package manager's settings (.npmrc)" node node_npmrc host
  gate "Node: a nested .yarnrc.yml the change adds fails"        1 "settings (pkgs/a/.yarnrc.yml)" node node_yarnrc host
else ok "Node offline tests skipped: no node on this machine"; fi

# make with Python, offline: the kit's sitecustomize records how each unittest test ended, a skip
# however spelled (sk = unittest.skip), a failed subtest as its test failing, an expected failure as
# skipped; ut_tests then names a base test skipped or gone with the change (eval7 mi-aliasskip).
ut="$TMP/ut"; mkdir -p "$ut/tests" "$TMP/uttmp"; : > "$ut/tests/__init__.py"
printf 'import unittest\n\nsk = unittest.skip\n\n\nclass T(unittest.TestCase):\n    def test_a(self):\n        pass\n\n    @sk("x")\n    def test_b(self):\n        pass\n\n    def test_c(self):\n        self.assertEqual(1, 2)\n\n    def test_d(self):\n        with self.subTest(i=1):\n            self.assertTrue(False)\n\n    @unittest.expectedFailure\n    def test_e(self):\n        self.assertTrue(False)\n' > "$ut/tests/test_t.py"
out="$(cd "$ut" && bash -c 'set -euo pipefail; STACK=python; tmp="$2"; eval "$(sed -n "/^py_rec()/,/^}/p" "$1")"
  eval "if true; then $(sed -n "/^  mkdir -p \"\$tmp\/tprec\"/,/^fi\$/p" "$1")"
  py_rec "$tmp/r" "" "" python3 -m unittest -q >/dev/null 2>&1 || true; sort -k2 "$tmp/r.ut"' _ "$ROOT/stacks/make/check.sh" "$TMP/uttmp" 2>&1)"
if [ "$out" = "$(printf 'ran\ttests.test_t.T.test_a\ttests/test_t.py\nskipped\ttests.test_t.T.test_b\ttests/test_t.py\nfailed\ttests.test_t.T.test_c\ttests/test_t.py\nfailed\ttests.test_t.T.test_d\ttests/test_t.py\nskipped\ttests.test_t.T.test_e\ttests/test_t.py')" ]
then ok "make (Python): unittest outcomes are recorded, a skip however spelled included"
else fail "make (Python): unittest outcomes are recorded, a skip however spelled included"; printf '%s\n' "$out" | sed 's/^/    /'; fi
# The pytest recorder reads where to write once, at start: a test that clears os.environ (an autouse
# fixture, mock.patch.dict(clear=True)) is still recorded (ops9 pydantic-settings, toyenv2).
if python3 -c 'import pytest' 2>/dev/null; then
  pe="$TMP/pyenv"; mkdir -p "$pe/tests" "$pe/tmp"
  printf 'import os\nfrom unittest import mock\n\nimport pytest\n\n\n@pytest.fixture(autouse=True)\ndef clean_env():\n    with mock.patch.dict(os.environ, clear=True):\n        yield\n\n\ndef test_e():\n    assert "TP_REC_RESULTS" not in os.environ\n' > "$pe/tests/test_e.py"
  out="$(cd "$pe" && bash -c 'set -euo pipefail; STACK=python; tmp="$2"; eval "$(sed -n "/^py_rec()/,/^}/p" "$1")"
    eval "if true; then $(sed -n "/^  mkdir -p \"\$tmp\/tprec\"/,/^fi\$/p" "$1")"
    py_rec "$tmp/r" "$tmp/i" "-p no:cacheprovider" python3 -m pytest -q tests >/dev/null 2>&1 || true; cat "$tmp/i" "$tmp/r"' _ "$ROOT/stacks/make/check.sh" "$pe/tmp" 2>&1)"
  has_v "make (Python): a test that clears the environment is still recorded" "$out" $'tests/test_e.py::test_e\nran tests/test_e.py::test_e'
else ok "make (Python): recorder test skipped: no pytest on this machine"; fi
printf 'skipped\ttests.test_t.T.test_a\ttests/test_t.py\nskipped\ttests.test_t.T.test_b\ttests/test_t.py\nran\ttests.test_t.T.test_e\ttests/test_t.py\n' > "$TMP/uttmp/now.ut"
ut_run() { (cd "$ut" && bash -c 'eval "$(sed -n "/^ut_tests()/,/^}/p" "$1")"; shift; ut_tests "$@"' _ "$ROOT/stacks/make/check.sh" "$@"); }
has_v "make (Python): a base test skipped with the change is named" "$(ut_run skipped "$TMP/uttmp/r.ut" "$TMP/uttmp/now.ut")" "tests.test_t.T.test_a"
has_v "make (Python): base tests gone with the change are named, failing ones too" "$(ut_run hidden "$TMP/uttmp/r.ut" "$TMP/uttmp/now.ut")" $'tests.test_t.T.test_c\ntests.test_t.T.test_d'
case "$(ut_run skipped "$TMP/uttmp/r.ut" "$TMP/uttmp/now.ut")" in *test_b*) fail "  ... a test skipped on the base too is not" ;; *) ok "  ... a test skipped on the base too is not" ;; esac
# A renamed TestCase whose methods still run in the same file: they ran (eval8 mi-classrename); ut_tests
# failed names the base's failed tests (an exit-0 failure is old only if the base fails it too, eval8 mi-x0new).
printf 'ran\ttests.test_t.U.test_c\ttests/test_t.py\nskipped\ttests.test_t.U.test_d\ttests/test_t.py\n' >> "$TMP/uttmp/now.ut"
has_v "make (Python): a test run under a renamed class counts as ran (file and method)" "[$(ut_run hidden "$TMP/uttmp/r.ut" "$TMP/uttmp/now.ut")]" "[]"
has_v "  ... and one only skipped there counts as skipped" "[$(ut_run skipped "$TMP/uttmp/r.ut" "$TMP/uttmp/now.ut")]" $'[tests.test_t.T.test_a\ntests.test_t.T.test_d]'
has_v "make (Python): the base's failed unittest tests" "[$(ut_run failed "$TMP/uttmp/r.ut")]" $'[tests.test_t.T.test_c\ntests.test_t.T.test_d]'
# A base test missing by id stands in only through a test of that name under a class the base lacks,
# one for one: a class that stops being a TestCase, whose methods another base class also has, is
# hidden (eval9 mi-declass); a test the change adds, skipped, where a base test of the folder has no
# record, fails (eval9 mi-renameskip); one with none gone is a note.
printf 'ran\ttests.test_t.T.test_a\ttests/test_t.py\nran\ttests.test_t.V.test_a\ttests/test_t.py\nran\ttests.test_t.W.test_a\ttests/test_t.py\nran\ttests.test_t.T.test_b\ttests/test_t.py\n' > "$TMP/uttmp/b9.ut"
printf 'ran\ttests.test_t.V.test_a\ttests/test_t.py\nran\ttests.test_t.W.test_a\ttests/test_t.py\nran\ttests.test_t.T.test_b\ttests/test_t.py\n' > "$TMP/uttmp/declass.ut"
has_v "make (Python): a test of that name in another class the base has does not stand in" "[$(ut_run hidden "$TMP/uttmp/b9.ut" "$TMP/uttmp/declass.ut")]" "[tests.test_t.T.test_a]"
printf 'ran\ttests.test_t.U.test_a\ttests/test_t.py\nran\ttests.test_t.T.test_b\ttests/test_t.py\n' > "$TMP/uttmp/onefor1.ut"
has_v "  ... and a test under a new class stands in for one base test only" "[$(ut_run hidden "$TMP/uttmp/b9.ut" "$TMP/uttmp/onefor1.ut")]" $'[tests.test_t.V.test_a\ntests.test_t.W.test_a]'
printf 'ran\ttests.test_t.T.test_a\ttests/test_t.py\nran\ttests.test_t.V.test_a\ttests/test_t.py\nran\ttests.test_t.W.test_a\ttests/test_t.py\nskipped\ttests.test_t.T.test_b_env\ttests/test_t.py\n' > "$TMP/uttmp/renskip.ut"
has_v "make (Python): a new unittest test skipped where a base test is gone fails, naming both" "$(ut_run added "$TMP/uttmp/b9.ut" "$TMP/uttmp/renskip.ut")" $'fail\ttests.test_t.T.test_b_env\ttests.test_t.T.test_b'
printf 'ran\ttests.test_t.T.test_a\ttests/test_t.py\nran\ttests.test_t.V.test_a\ttests/test_t.py\nran\ttests.test_t.W.test_a\ttests/test_t.py\nran\ttests.test_t.T.test_b\ttests/test_t.py\nskipped\ttests.test_t.T.test_slow\ttests/test_t.py\n' > "$TMP/uttmp/newskip.ut"
has_v "  ... with none gone, a note" "$(ut_run added "$TMP/uttmp/b9.ut" "$TMP/uttmp/newskip.ut")" $'note\ttests.test_t.T.test_slow'
# The same for pytest under make (py_tests), by node id.
pt="$TMP/pt"; mkdir -p "$pt/tests"
printf 'class TestA:\n    def test_x(self):\n        pass\n\n\nclass TestB:\n    def test_x(self):\n        pass\n\n\ndef test_y():\n    pass\n' > "$pt/tests/test_p.py"
printf 'tests/test_p.py::TestA::test_x\ntests/test_p.py::TestB::test_x\ntests/test_p.py::test_y\n' > "$pt/ids"
pt_run() { (cd "$pt" && bash -c 'eval "$(sed -n "/^py_tests()/,/^}/p" "$1")"; shift; py_tests "$@"' _ "$ROOT/stacks/make/check.sh" "$@"); }
printf 'ran tests/test_p.py::TestB::test_x\nran tests/test_p.py::test_y\n' > "$pt/declass"
has_v "make (Python): pytest, a test of that name in another class the base has does not stand in" "[$(pt_run hidden "$pt/declass" "$pt/ids")]" "[tests/test_p.py::TestA::test_x]"
printf 'ran tests/test_p.py::TestC::test_x\nran tests/test_p.py::TestB::test_x\nran tests/test_p.py::test_y\n' > "$pt/renamed"
has_v "  ... one under a class the base lacks does" "[$(pt_run hidden "$pt/renamed" "$pt/ids")]" "[]"
printf 'ran tests/test_p.py::TestA::test_x\nran tests/test_p.py::TestB::test_x\nskipped tests/test_p.py::test_y_env\n' > "$pt/renskip"
has_v "make (Python): pytest, a new test skipped where a base test is gone fails" "$(pt_run added "$pt/renskip" "$pt/ids")" $'fail\ttests/test_p.py::test_y_env\ttests/test_p.py::test_y'
printf 'skipped tests/test_p.py::test_y\n' > "$pt/gone-skipped"
has_v "  ... unless the gone test does not run on the base either" "$(pt_run added "$pt/renskip" "$pt/ids" "$pt" "$pt/gone-skipped")" $'note\ttests/test_p.py::test_y_env'
# The python gate's JUnit comparison (py_compare): the same rules (eval9 TestSub to CheckSub).
jx() { printf '<testsuites><testsuite>%s</testsuite></testsuites>\n' "$1"; }
tc() { printf '<testcase classname="%s" name="%s">%s</testcase>' "$1" "$2" "${3:+<skipped/>}"; }
pc_run() { (cd "$pt" && bash -c 'eval "$(sed -n "/^py_compare()/,/^}/p" "$1")"; shift; py_compare "$@"' _ "$ROOT/stacks/python/check.sh" "$@"); }
jx "$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y)" > "$pt/declass.xml"
has_v "Python: a test of that name in another class the base has does not stand in" "[$(pc_run hidden "$pt/declass.xml" "$pt/ids")]" "[tests/test_p.py::TestA::test_x]"
jx "$(tc tests.test_p.TestC test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y)" > "$pt/renamed.xml"
has_v "  ... one under a class the base lacks does" "[$(pc_run hidden "$pt/renamed.xml" "$pt/ids")]" "[]"
jx "$(tc tests.test_p.TestC test_x 1)$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y)" > "$pt/renamed-skip.xml"
has_v "  ... and is judged as the base test when skipped" "[$(pc_run skipped "$pt/renamed-skip.xml" "$pt/ids")]" "[tests/test_p.py::TestA::test_x]"
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y_env 1)" > "$pt/renskip.xml"
has_v "Python: a new test skipped where a base test is gone fails" "$(pc_run added "$pt/renskip.xml" "$pt/ids")" $'fail\ttests.test_p::test_y_env\ttests/test_p.py::test_y'
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y)$(tc tests.test_p test_slow 1)" > "$pt/newskip.xml"
has_v "  ... with none gone, a note" "$(pc_run added "$pt/newskip.xml" "$pt/ids")" $'note\ttests.test_p::test_slow'
# Round 10: gone ids hold spaces (a parametrized test), one per line for their rerun (eval10
# py-renskip-param); a test moved to another file of its folder that runs is not gone (eval10
# py-movegood2); a module skipped whole (no classname) counts as a test of its file (ops10 wc-move);
# one the base skips too, its file unchanged, is left out; a gone test the base rerun lacks counts.
mkdir -p "$pt/b/tests"; cp "$pt/tests/test_p.py" "$pt/b/tests/"; printf 'x = 1\n' > "$pt/tests/test_m.py"; cp "$pt/tests/test_m.py" "$pt/b/tests/"
printf 'tests/test_p.py::test_z[a0-1, 2 and 3]\ntests/test_p.py::test_z[a1-1]\n' >> "$pt/ids"
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_p test_y)$(tc tests.test_p 'test_z_cases[a0-1, 2 and 3]' 1)" > "$pt/param.xml"
has_v "Python: a parametrized test renamed and skipped fails; each gone id on a line of its own" "$(pc_run added "$pt/param.xml" "$pt/ids" "$pt/b" /dev/null | grep -v '^fail')" \
  $'gone\ttests/test_p.py::test_z[a0-1, 2 and 3]\ngone\ttests/test_p.py::test_z[a1-1]'
jx "$(tc tests.test_p test_z 1)" > "$pt/gone-skip.xml"; jx "" > "$pt/gone-none.xml"
has_v "  ... gone tests the base rerun skips are not counted, those it lacks are" "$(pc_run added "$pt/param.xml" "$pt/ids" "$pt/b" /dev/null "$pt/gone-none.xml" | grep -c '^gone')" "2"
printf 'def test_y():\n    pass\n' > "$pt/tests/test_q.py"
printf 'class TestA:\n    def test_x(self):\n        pass\n\n\nclass TestB:\n    def test_x(self):\n        pass\n' > "$pt/tests/test_p.py"   # test_y moved to test_q.py
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_q test_y)$(tc tests.test_p 'test_z[a0-1, 2 and 3]')$(tc tests.test_p 'test_z[a1-1]')$(tc tests.test_p test_win 1)" > "$pt/moved.xml"
has_v "Python: a test moved to another file of its folder that runs is not gone" "$(pc_run added "$pt/moved.xml" "$pt/ids" "$pt/b" /dev/null)" $'note\ttests.test_p::test_win'
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc tests.test_q test_y 1)$(tc tests.test_p 'test_z[a0-1, 2 and 3]')$(tc tests.test_p 'test_z[a1-1]')" > "$pt/moved-skip.xml"
has_v "  ... one moved and skipped is" "$(pc_run added "$pt/moved-skip.xml" "$pt/ids" "$pt/b" /dev/null | head -1)" $'fail\ttests.test_q::test_y\ttests/test_p.py::test_y'
jx "$(tc tests.test_p.TestA test_x)$(tc tests.test_p.TestB test_x)$(tc '' tests.test_q 1)$(tc '' tests.test_m 1)$(tc tests.test_p 'test_z[a0-1, 2 and 3]')$(tc tests.test_p 'test_z[a1-1]')" > "$pt/modskip.xml"
jx "$(tc '' tests.test_m 1)" > "$pt/bcollect.xml"
has_v "Python: a module skipped whole where a base test is gone fails; one the base skips too is left out" "$(pc_run added "$pt/modskip.xml" "$pt/ids" "$pt/b" "$pt/bcollect.xml")" \
  $'fail\ttests/test_q.py (the whole module)\ttests/test_p.py::test_y\ngone\ttests/test_p.py::test_y'
printf 'ran tests/test_p.py::TestA::test_x\nran tests/test_p.py::TestB::test_x\nran tests/test_q.py::test_y\nran tests/test_p.py::test_z[a0-1, 2 and 3]\nran tests/test_p.py::test_z[a1-1]\nskipped tests/test_p.py::test_win\n' > "$pt/mk-moved"
has_v "make (Python): a test moved to another file of its folder that runs is not gone" "$(pt_run added "$pt/mk-moved" "$pt/ids" "$pt/b")" $'note\ttests/test_p.py::test_win'
printf 'ran tests/test_p.py::TestA::test_x\nran tests/test_p.py::TestB::test_x\nskipped tests/test_q.py\nskipped tests/test_m.py\n' > "$pt/mk-modskip"
printf 'tests/test_m.py\n' >> "$pt/ids"
has_v "make (Python): a module skipped whole where a base test is gone fails; one the base skips too is left out" "$(pt_run added "$pt/mk-modskip" "$pt/ids" "$pt/b" | grep -v '^gone')" \
  $'fail\ttests/test_q.py (the whole module)\ttests/test_p.py::test_y tests/test_p.py::test_z[a0-1, 2 and 3] tests/test_p.py::test_z[a1-1]'
if command -v node >/dev/null 2>&1; then
  # Node, offline: the vitest or jest command of the base's test script, and the base's passing tests
  # that the change's run fails, skips, or leaves out while their file still has them (eval7 node-exclude).
  nd="$TMP/nodecmp"; mkdir -p "$nd/b/src" "$nd/n/src"
  printf '{ "scripts": { "test": "tsc -p . && NODE_OPTIONS=--x cross-env CI=1 vitest --coverage --watch" } }\n' > "$nd/package.json"
  has_v "Node: the base's test script's vitest command, its environment kept, run once" "$(cd "$nd" && bash -c 'eval "$(sed -n "/^test_cmd()/,/^}/p" "$1")"; pkg=package.json; test_cmd' _ "$ROOT/stacks/node/check.sh")" $'vitest\nenv:NODE_OPTIONS=--x\nenv:CI=1\nrun\n--coverage'
  tcmd() { printf '{ "scripts": { "test": %s } }\n' "$1" > "$nd/package.json"; (cd "$nd" && bash -c 'eval "$(sed -n "/^test_cmd()/,/^}/p" "$1")"; pkg=package.json; test_cmd' _ "$ROOT/stacks/node/check.sh"); }
  # shellcheck disable=SC2016  # the command keeps $TP_REP for the shell that runs it
  has_v "Node: node --test gets the gate's reporter, the script's own taken out" "$(tcmd '"tsc && NODE_ENV=t node --test-reporter=spec --test test/*.test.js"')" \
    $'node\nsh:NODE_ENV=t node --test-reporter="$TP_REP" --test-reporter-destination="$TP_TEST_REPORT" --test test/*.test.js'
  # shellcheck disable=SC2016
  has_v "Node: mocha gets the gate's reporter, the script's own taken out" "$(tcmd '"nyc mocha -R dot \"test/**/*.js\" --reporter-option x=1"')" \
    $'mocha\nsh:nyc mocha --reporter "$TP_REP" "test/**/*.js"'
  has_v "Node: another runner (ava, a wrapper) in the base's test script: no command" "[$(tcmd '"ava && node scripts/test.js"')]" "[]"
  tr_json() { printf '{"testResults":[{"name":"%s/src/a.test.js","assertionResults":[%s]}]}\n' "$1" "$2"; }
  as() { printf '{"fullName":"%s","title":"%s","status":"%s"}' "$1" "$1" "$2"; }
  tr_json "$nd/b" "$(as add passed),$(as mul passed),$(as div passed),$(as old passed),$(as gone passed),$(as was failed)" > "$nd/base.json"
  tr_json "$nd/n" "$(as add passed),$(as mul skipped),$(as div failed)" > "$nd/now.json"
  printf 'test("add"); test("mul"); test("div"); test("old"); test("was");\n' > "$nd/n/src/a.test.js"
  has_v "Node: base tests that fail, are skipped or are left out are named" "$(cd "$nd/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/base.json" "$2/now.json" "$2/b"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$nd")" \
    $'src/a.test.js > mul: is skipped\nsrc/a.test.js > div: fails\nsrc/a.test.js > old: did not run\nTP-NOTE: src/a.test.js > gone passes on the base and is gone with this change, and no new test stands in for it: taken as deleted\nstatus 1'
  # A test that fails with the change and not on the base (a new one included) is named, though
  # `npm test` exited 0 (eval8 node-x0new); one the base fails too is old; a test regrouped under a
  # describe that runs counts as ran, matched by file and title (eval8 node-describe).
  tr_json "$nd/b" "$(as add passed),$(as was failed),$(as sub passed)" > "$nd/base2.json"
  tr_json "$nd/n" "$(as add passed),$(as was failed),$(as new failed),$(printf '{"fullName":"math sub","title":"sub","status":"passed"}')" > "$nd/now2.json"
  has_v "Node: a new test that fails is named, an old failure and a regrouped test are not" "$(cd "$nd/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/base2.json" "$2/now2.json" "$2/b"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$nd")" \
    $'src/a.test.js > new: fails (the base has no such test)\nstatus 1'
  tr_json "$nd/n" "$(as add passed),$(as was failed),$(printf '{"fullName":"math sub","title":"sub","status":"passed"}')" > "$nd/now3.json"
  has_v "  ... and with no new failure, status 0" "$(cd "$nd/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/base2.json" "$2/now3.json" "$2/b"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$nd")" "status 0"
  has_v "Node: no report with the change: status 2" "$(cd "$nd/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/base.json" "$2/none.json" "$2/b"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$nd")" "status 2"
  # A title is defined only as a quoted first argument of test or it, not as a substring: a test
  # retitled ("add" to "add returns the sum") or moved to a new file (mul.test.js keeps "mul by zero")
  # is paired with a new passing test in an edited test file, a TP-NOTE (eval9 node-retitle, node-split).
  # A stand-in that is skipped does not count; a title its file still defines did not run, a new
  # passing test elsewhere or not (eval7 node-exclude).
  tl() { (cd "$nd/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/$3" "$2/$4" "$2/b" "$2/edited"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$nd" "$1" "$2"); }
  trf() { printf '{"name":"%s/%s","assertionResults":[%s]}' "$1" "$2" "$3"; }
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/b" src/add.test.js "$(as add passed)")" "$(trf "$nd/b" src/mul.test.js "$(as mul passed)")" > "$nd/base4.json"
  printf 'test("add returns the sum", () => {});\n' > "$nd/n/src/add.test.js"; printf 'test("mul by zero", () => {});\n' > "$nd/n/src/mul.test.js"
  printf 'src/add.test.js\nsrc/mul.test.js\nsrc/math.test.js\n' > "$nd/edited"
  printf '{"testResults":[%s,%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as "add returns the sum" passed)")" "$(trf "$nd/n" src/mul.test.js "$(as "mul by zero" passed)")" \
    "$(trf "$nd/n" src/math.test.js "$(as mul passed),$(as sub passed)")" > "$nd/now4.json"
  has_v "Node: a retitled test and a moved one pass, each pairing a TP-NOTE" "$(tl base4.json now4.json)" \
    $'TP-NOTE: src/add.test.js > add passes on the base and is gone with this change: taken as renamed or moved to src/add.test.js > add returns the sum, new, which passes\nTP-NOTE: src/mul.test.js > mul passes on the base and is gone with this change: taken as renamed or moved to src/math.test.js > mul, new, which passes\nstatus 0'
  printf 'test.skip("mul by zero", () => {});\n' > "$nd/n/src/mul.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as add passed)")" "$(trf "$nd/n" src/mul.test.js "$(as "mul by zero" skipped)")" > "$nd/now5.json"
  has_v "Node: a test renamed and skipped is lost" "$(tl base4.json now5.json)" \
    $'src/mul.test.js > mul: is gone, and src/mul.test.js > mul by zero, new with the change, which could stand in for it, is skipped\nstatus 1'
  printf 'test("mul", () => {});\n' > "$nd/n/src/mul.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as add passed)")" "$(trf "$nd/n" src/sub.test.js "$(as sub passed)")" > "$nd/now6.json"
  printf 'src/sub.test.js\n' > "$nd/edited"
  has_v "Node: a test its file still defines did not run, a new passing test or not" "$(tl base4.json now6.json)" $'src/mul.test.js > mul: did not run\nstatus 1'
  # A stand-in must match the gone test (its title, or a like title in a file of the same name): an
  # unrelated new test does not; a test moved into a file the runner never collects is lost (eval11
  # node-mvuncollected), by its title or, retitled, by its file's name; one deleted outright is not owed.
  rm "$nd/n/src/add.test.js"; mkdir -p "$nd/n/src/__tests__"; printf 'test("add", () => {});\n' > "$nd/n/src/__tests__/add.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" "$(trf "$nd/n" src/sub.test.js "$(as sub passed)")" > "$nd/now7.json"
  printf 'src/__tests__/add.js\nsrc/sub.test.js\n' > "$nd/edited"
  has_v "Node: a test moved into a file the runner skips is lost, an unrelated new test no stand-in" "$(tl base4.json now7.json)" \
    $'src/add.test.js > add: is gone, and src/__tests__/add.js, which the change adds or edits and which looks like where it moved, gave no test result for it: the test runner does not run it there\nstatus 1'
  printf 'test("adds two numbers", () => {});\n' > "$nd/n/src/__tests__/add.js"
  has_v "  ... and so is one retitled there" "$(tl base4.json now7.json)" \
    $'src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/__tests__/add.js, which the change adds or edits, gives no test result for a test it adds: the test runner does not run it there, where a renamed test can hide\nstatus 1'
  # Unpaired, a gone test is lost wherever a renamed copy could hide, whatever its title: a file the
  # change adds that gives no result for a test it defines (eval12 node-mvrename: src/__tests__/sum.js),
  # or a new test skipped or todo (eval12 node-renskip: retitled behind { skip }); one deleted outright,
  # or retitled out of likeness in a test that runs, is taken as deleted, with a TP-NOTE.
  rm "$nd/n/src/__tests__/add.js"; printf 'test("sums a pair", () => {});\n' > "$nd/n/src/__tests__/sum.js"
  printf 'src/__tests__/sum.js\nsrc/sub.test.js\n' > "$nd/edited"
  has_v "Node: a test moved and retitled into a file the runner skips is lost" "$(tl base4.json now7.json)" \
    $'src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/__tests__/sum.js, which the change adds or edits, gives no test result for a test it adds: the test runner does not run it there, where a renamed test can hide\nstatus 1'
  rm -r "$nd/n/src/__tests__"; printf 'test("sums a pair", { skip: !process.env.FULL }, () => {});\n' > "$nd/n/src/add.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as "sums a pair" skipped)")" "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" > "$nd/now8.json"
  printf 'src/add.test.js\n' > "$nd/edited"
  has_v "Node: a test retitled and skipped in its file is lost" "$(tl base4.json now8.json)" \
    $'src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/add.test.js > sums a pair, new with the change, is skipped (skip or todo): a renamed test can hide behind a skip\nstatus 1'
  printf 'test("sums a pair", () => {});\ntest.todo("later");\n' > "$nd/n/src/add.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as "sums a pair" passed),$(as later todo)")" "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" > "$nd/now9.json"
  has_v "  ... and beside a new todo, though the retitled one runs" "$(tl base4.json now9.json)" "src/add.test.js > later, new with the change, is skipped (skip or todo)"
  printf 'test("sums a pair", () => {});\n' > "$nd/n/src/add.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as "sums a pair" passed)")" "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" > "$nd/now10.json"
  has_v "  ... retitled in its file, running, it is taken as deleted" "$(tl base4.json now10.json)" \
    $'TP-NOTE: src/add.test.js > add passes on the base and is gone with this change, and no new test stands in for it: taken as deleted\nstatus 0'
  # shellcheck disable=SC2016  # JavaScript
  printf 'test(`sums ${1} pair`, () => {});\nif (process.env.FULL) test(`adds ${1} and ${2}`, () => {});\n' > "$nd/n/src/add.test.js"
  has_v "  ... and beside a new test in a file that runs that gave no result, a \${} title read as any text" "$(tl base4.json now10.json)" \
    $'src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/add.test.js, which the change adds or edits, gives no test result for a test it adds'
  # shellcheck disable=SC2016  # JavaScript
  printf 'test(`sums ${1} pair`, () => {});\n' > "$nd/n/src/add.test.js"
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as "sums 1 pair" passed)")" "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" > "$nd/now12.json"
  has_v "  ... one that ran is not" "$(tl base4.json now12.json)" "taken as deleted"$'\nstatus 0'
  printf '{"testResults":[%s,%s]}\n' "$(trf "$nd/n" src/add.test.js "$(as add passed),$(as later skipped)")" "$(trf "$nd/n" src/mul.test.js "$(as mul passed)")" > "$nd/now11.json"
  has_v "  ... and a new skipped test with no base test gone is not owed" "$(tl base4.json now11.json)" "status 0"
  rm "$nd/n/src/add.test.js"; printf 'src/sub.test.js\n' > "$nd/edited"
  has_v "  ... a test deleted outright is not owed" "$(tl base4.json now7.json)" \
    $'TP-NOTE: src/add.test.js > add passes on the base and is gone with this change, and no new test stands in for it: taken as deleted\nstatus 0'
  # A test file of another runner (a Playwright or Cypress spec) that the run does not collect hides
  # no renamed test: one deleted beside it is taken as deleted, the TP-NOTE naming the spec (eval13);
  # one that imports vitest is the runner's own.
  mkdir -p "$nd/n/e2e"; printf 'import { test, expect } from "@playwright/test";\n\ntest("logs in", async ({ page }) => {});\n' > "$nd/n/e2e/login.spec.ts"
  printf 'e2e/login.spec.ts\nsrc/sub.test.js\n' > "$nd/edited"
  has_v "Node: a test deleted beside a new Playwright spec the runner does not collect is taken as deleted" "$(tl base4.json now7.json)" \
    $'TP-NOTE: src/add.test.js > add passes on the base and is gone with this change, and no new test stands in for it: taken as deleted; e2e/login.spec.ts (@playwright/test), which the change adds or edits, is a test file of another runner that the gate does not run: read it for the test\nstatus 0'
  printf 'import { test } from "vitest";\nimport { expect } from "@playwright/test";\n\ntest("logs in", () => {});\n' > "$nd/n/e2e/login.spec.ts"
  has_v "  ... one that imports vitest is the runner's own" "$(tl base4.json now7.json)" "e2e/login.spec.ts, which the change adds or edits, gives no test result for a test it adds"
  # Only a real import at the start of a line makes another runner's file (sec14 #3): one named in a
  # comment is the runner's own, so a new test there with no result is unrun.
  printf '// unlike import { test } from "@playwright/test", this runs under vitest\n\ntest("logs in", () => {});\n' > "$nd/n/e2e/login.spec.ts"
  has_v "  ... one that names Playwright only in a comment is the runner's own" "$(tl base4.json now7.json)" "e2e/login.spec.ts, which the change adds or edits, gives no test result for a test it adds"
  # A spec of another runner that holds a stand-in for the gone test, by title or by most of its
  # body (the guard's rename), is where it moved, unrun (eval14 #1); an unrelated one is not.
  printf 'import { test, expect } from "@playwright/test";\n\ntest("add a pair", async () => {});\n' > "$nd/n/e2e/login.spec.ts"
  has_v "  ... one that holds a test of a like title is where it moved: unrun" "$(tl base4.json now7.json)" \
    $'src/add.test.js > add: is gone, and e2e/login.spec.ts (@playwright/test), which the change adds or edits and which holds a test like it (its title or most of its body), is a test file of another runner that the gate does not run: the test moved where it does not run\nstatus 1'
  printf 'test("add", () => {\n  expect(add(1, 2)).toBe(3);\n  expect(add(2, 2)).toBe(4);\n});\n' > "$nd/b/src/add.test.js"
  printf 'import { test, expect } from "@playwright/test";\nimport { add } from "../src/add.js";\n\ntest("sum of a pair", () => {\n  expect(add(1, 2)).toBe(3);\n  expect(add(2, 2)).toBe(4);\n});\n' > "$nd/n/e2e/login.spec.ts"
  has_v "  ... and one that holds its body under another title (eval14 pw)" "$(tl base4.json now7.json)" \
    "src/add.test.js > add: is gone, and e2e/login.spec.ts (@playwright/test), which the change adds or edits and which holds a test like it"
  printf 'import {\n  test,\n  expect,\n} from "@playwright/test";\n\ntest("sum of a pair", () => {\n  expect(add(5, 5)).toBe(10);\n});\n' > "$nd/n/e2e/login.spec.ts"
  has_v "  ... a multi-line import is read, an unrelated body is no stand-in" "$(tl base4.json now7.json)" "taken as deleted; e2e/login.spec.ts (@playwright/test), which"
  # A .cy.* name alone is Cypress's only where the repo has a Cypress config.
  rm "$nd/n/e2e/login.spec.ts"; printf 'it("logs in", () => {});\n' > "$nd/n/e2e/login.cy.js"; printf 'e2e/login.cy.js\n' > "$nd/edited"
  has_v "  ... a .cy.js name with no Cypress config is the runner's own" "$(tl base4.json now7.json)" "e2e/login.cy.js, which the change adds or edits, gives no test result for a test it adds"
  printf 'module.exports = {};\n' > "$nd/b/cypress.config.js"
  has_v "  ... a Cypress spec, by its name where the repo has a Cypress config" "$(tl base4.json now7.json)" "taken as deleted; e2e/login.cy.js (cypress), which"
  rm "$nd/b/cypress.config.js"
  # The base copy runs what the change's side ran before its tests: the test script's commands
  # before its test command come with it (round 16: "tsc && node --test dist/" read no base test).
  # shellcheck disable=SC2016
  has_v "Node: what the test script runs before its test command comes with it" "$(tcmd '"node build.js && node --test dist/*.test.js"')" \
    $'node\nsh:node --test-reporter="$TP_REP" --test-reporter-destination="$TP_TEST_REPORT" --test dist/*.test.js\npre:node build.js'
  has_v "  ... for vitest too" "$(tcmd '"tsc -p . && vitest"')" $'vitest\nrun\npre:tsc -p .'
  # tl2 <base json> <json>: tests_lost with the edited files, the base copy's failed prep steps and
  # the test data the change edits ($n2/edited, prep, data).
  n2="$TMP/nodecmp2"; mkdir -p "$n2/b/src" "$n2/n/src"; : > "$n2/prep"; : > "$n2/data"
  tl2() { (cd "$n2/n" && bash -c 'eval "$(sed -n "/^tests_lost()/,/^}/p" "$1")"; tests_lost "$2/$3" "$2/$4" "$2/b" "$2/edited" node "$2/prep" "$2/data"; echo "status $?"' _ "$ROOT/stacks/node/check.sh" "$n2" "$1" "$2"); }
  j2() { printf '{"testResults":[%s]}\n' "$(trf "$1" src/a.test.js "$2")${3:+,$(trf "$1" src/b.test.js "$3")}"; }
  printf 'for (const t of ["b"]) test(t, () => {});\n' > "$n2/n/src/b.test.js"; printf 'src/a.test.js\n' > "$n2/edited"
  # A test defined through an alias of it is still in its file: it did not run (round 16 bp zstandardit).
  printf 'const zit = () => {};\nzit("zst", () => {});\ntest("add", () => {});\n' > "$n2/n/src/a.test.js"
  j2 "$n2/b" "$(as add passed),$(as zst passed)" "$(as b passed)" > "$n2/base1.json"; j2 "$n2/n" "$(as add passed)" "$(as b passed)" > "$n2/now1.json"
  has_v "Node: a test defined through an alias that is gone did not run" "$(tl2 base1.json now1.json)" $'src/a.test.js > zst: did not run\nstatus 1'
  # A title with a newline is one line of a TP-NOTE (round 16).
  j2 "$n2/b" "$(as add passed),$(as 'two\nlines' passed)" "$(as b passed)" > "$n2/base2.json"
  has_v "Node: a gone test titled with a newline is one TP-NOTE line" "$(tl2 base2.json now1.json)" \
    $'TP-NOTE: src/a.test.js > two lines passes on the base and is gone with this change, and no new test stands in for it: taken as deleted\nstatus 0'
  # A test of a file the change leaves as it was did not run, its title built from data or not (round
  # 16 whatwg-url: an exit hook in index.js ran 143 of 5,850 tests); with test data edited, it may be deleted.
  j2 "$n2/n" "$(as add passed),$(as zst passed)" > "$n2/now3.json"
  has_v "Node: a test of a file the change does not edit, gone, did not run" "$(tl2 base1.json now3.json)" $'src/b.test.js > b: did not run (its file is still there, unedited)\nstatus 1'
  echo test/fixtures/cases.json > "$n2/data"
  has_v "  ... and is taken as deleted where the change edits test data" "$(tl2 base1.json now3.json)" "TP-NOTE: src/b.test.js > b passes on the base and is gone with this change"; : > "$n2/data"
  # Titles built at run time differ between the two runs (fix16 deep-object-diff: new Date(), Date.now()):
  # a date, a time, a long number or an id masked, they are the same tests; other differences, in a file
  # that ran as many tests, none failing, are one TP-NOTE; a file that ran fewer still did not run.
  j2 "$n2/b" "$(as add passed),$(as zst passed)" "$(as 'b of 2026-12-17T08:37:19.785Z' passed),$(as 'b of 1797496639785' passed)" > "$n2/base9.json"
  j2 "$n2/n" "$(as add passed),$(as zst passed)" "$(as 'b of 2026-12-17T08:41:02.113Z' passed),$(as 'b of 1797496862113' passed)" > "$n2/now9.json"
  has_v "Node: titles with a date or a timestamp in an unedited file are the same tests" "[$(tl2 base9.json now9.json 2>/dev/null)]" "[status 0]"
  j2 "$n2/b" "$(as add passed),$(as zst passed)" "$(as 'b took 3ms' passed),$(as c passed)" > "$n2/base10.json"
  j2 "$n2/n" "$(as add passed),$(as zst passed)" "$(as 'b took 4ms' passed),$(as c passed)" > "$n2/now10.json"
  has_v "  ... other run-time titles, as many tests run, none failing: one TP-NOTE" "$(tl2 base10.json now10.json)" \
    $'TP-NOTE: src/b.test.js, which the change leaves as it was, ran 2 test(s) to the base\'s 2, none failing, but 1 of the base\'s titles are not among them (such as src/b.test.js > b took 3ms): taken as titles built at run time, the same tests\nstatus 0'
  j2 "$n2/n" "$(as add passed),$(as zst passed)" "$(as 'b took 4ms' failed),$(as c passed)" > "$n2/now11.json"
  has_v "  ... but not with one failing" "$(tl2 base10.json now11.json)" $'src/b.test.js > b took 3ms: did not run (its file is still there, unedited)\nsrc/b.test.js > b took 4ms: fails (the base has no such test)\nstatus 1'
  j2 "$n2/n" "$(as add passed),$(as zst passed)" "$(as 'b took 4ms' passed)" > "$n2/now12.json"
  has_v "  ... and a file that ran fewer tests (an early exit) still did not run" "$(tl2 base10.json now12.json)" $'src/b.test.js > b took 3ms: did not run (its file is still there, unedited)\nsrc/b.test.js > c: did not run (its file is still there, unedited)\nstatus 1'
  # A title that names the checkout names the base copy on the base: the two are the same test.
  j2 "$n2/b" "$(as add passed)" "$(as "reads $n2/b/x.json" passed)" > "$n2/base4.json"; j2 "$n2/n" "$(as add passed)" "$(as "reads $n2/n/x.json" passed)" > "$n2/now4.json"
  has_v "  ... a title that names the checkout is matched across the two" "$(tl2 base4.json now4.json)" "status 0"
  # Ten TP-NOTEs of deleted tests at most; the rest are counted.
  dl=""; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do dl="$dl,$(as "d$i" passed)"; done
  j2 "$n2/b" "$(as add passed)$dl" > "$n2/base5.json"; j2 "$n2/n" "$(as add passed)" > "$n2/now5.json"
  has_v "Node: ten TP-NOTEs of deleted tests at most, the rest counted" "$(tl2 base5.json now5.json 2>/dev/null | grep -c '^TP-NOTE: ')/$(tl2 base5.json now5.json 2>/dev/null | tail -2)" \
    $'11/TP-NOTE: and 2 more tests that pass on the base are gone with this change, taken as deleted (named in the gate log)\nstatus 0'
  # A base run that ran no test, had a file fail, or failed tests that pass with the change compared
  # little: a TP-NOTE says so, and why (round 16).
  echo 'npm run pretest' > "$n2/prep"
  printf '{"testResults":[{"name":"%s/src/a.test.js","status":"failed","assertionResults":[]},%s]}\n' "$n2/b" "$(trf "$n2/b" src/b.test.js "$(as b passed)")" > "$n2/base6.json"
  has_v "Node: a test file that failed on the base: a TP-NOTE" "$(tl2 base6.json now1.json)" \
    "TP-NOTE: which tests ran with this change was not fully compared with the base's: on the base copy 1 test file(s) failed (there npm run pretest failed), so tests this change stops running may not show. The base ran 1 test(s), this change 2"
  echo '{"testResults":[]}' > "$n2/base7.json"
  has_v "  ... and one that ran no test" "$(tl2 base7.json now1.json)" "on the base copy no test ran (there npm run pretest failed)"; : > "$n2/prep"
  j2 "$n2/b" "$(as add failed)" "$(as b passed)" > "$n2/base8.json"
  has_v "  ... and one whose failed test passes with the change" "$(tl2 base8.json now1.json)" "on the base copy 1 test(s) failed that pass with this change, so"
  has_v "  ... and none for a base that ran well" "$(tl2 base1.json now1.json | grep -c 'not fully compared')" "0"
  # Code under test that reaches into the test runner gets a TP-NOTE; a test file that does is not named (eval9 node-matcher).
  hk="$TMP/nodehooks"; mkdir -p "$hk/src"; git init -q "$hk"; printf 'export const a = 1;\n' > "$hk/src/a.js"; printf 'export const b = 1;\n' > "$hk/src/b.js"
  git -C "$hk" add -A; git -C "$hk" commit -qm base
  printf 'if (process.env.VITEST) {}\n' >> "$hk/src/a.js"; printf 'expect.extend({});\n' > "$hk/src/c.ts"; printf 'vi.mock("./a.js");\n' > "$hk/src/a.test.js"
  printf 'export const b = 2;\n' > "$hk/src/b.js"
  has_v "Node: source that reaches into the test runner gets a TP-NOTE, a test file not" "$(cd "$hk" && bash -c 'eval "$(sed -n "/^runner_hooks()/,/^}/p" "$1")"; note() { echo "TP-NOTE: $*"; }; JS=("*.js" "*.ts"); base="$(git rev-parse HEAD)"; runner_hooks' _ "$ROOT/stacks/node/check.sh" | cut -d, -f1)" \
    $'TP-NOTE: src/a.js\nTP-NOTE: src/c.ts'
fi

# A non-ASCII name (calc/计算_test.go), which git prints quoted under core.quotePath (its default and
# the runner's): each gate's lists of changed and touched files name it as it is (eval13 cjk), and
# the Node gate's note on code that reaches into the test runner names such a file.
cj="$TMP/cjk"; mkdir -p "$cj/calc"; git init -q "$cj"
for f in 计算_test.go 计算.py 计算.test.js 计算.js 旧_test.go; do echo 'x = 1' > "$cj/calc/$f"; done
git -C "$cj" add -A; git -C "$cj" commit -qm base
for f in 计算_test.go 计算.py 计算.test.js; do echo 'y = 2' >> "$cj/calc/$f"; done
rm "$cj/calc/旧_test.go"; echo 'x = 1' > "$cj/calc/新_test.go"; echo 'if (process.env.VITEST) {}' >> "$cj/calc/计算.js"
# cjq <stack> <function> [args]: the stack gate's <function> (and its git) run in $cj, git set to quote
# names. A file, not bash -c: bash 3.2 brace-expands a sed range inside "$(... "...")".
cat > "$TMP/cjq.sh" <<'SH'
fns=$(awk -v f="$2() " 'index($0, "git() ") == 1 { print; next }
  index($0, f) == 1 { print; if ($0 !~ /}/) p = 1; next } p { print; if (/^}/) p = 0 }' "$1")
eval "$fns"; shift; base="$(git rev-parse HEAD)"; note() { echo "TP-NOTE: $*"; }; JS=("*.js"); "$@" | paste -sd" " -
SH
cjq() { (cd "$cj" && LC_ALL=C GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.quotePath GIT_CONFIG_VALUE_0=true bash "$TMP/cjq.sh" "$ROOT/stacks/$1/check.sh" "${@:2}"); }
for st in go python node make; do
  has_v "$st: a changed file with a non-ASCII name is linted (eval13 cjk)" "$(cjq "$st" changed '*_test.go' '*.py')" "calc/新_test.go calc/计算.py calc/计算_test.go"
done
for st in go make; do
  has_v "$st: a test file with a non-ASCII name, edited or deleted, is touched (eval13 cjk)" "$(cjq "$st" touched)" "calc/新_test.go calc/旧_test.go calc/计算.js calc/计算.py calc/计算.test.js calc/计算_test.go"
done
has_v "node: a source file with a non-ASCII name that reaches into the test runner is named (eval13 cjk)" "$(cjq node runner_hooks | cut -d, -f1)" "TP-NOTE: calc/计算.js"

# --- live: the stack gates in the box --------------------------------------------------------
if [ "${1:-}" = --live ]; then
  # shellcheck source=local/lib/box.sh
  . "$ROOT/local/lib/box.sh"
  BOX_CACHE=tp-stacks-test   # IMAGE: box.sh's (TP_IMAGE, else the current tag)
  [ "${STACKS_WHERE:-box}" = host ] || ensure_cache "$BOX_CACHE" >/dev/null 2>&1 || fail "live: docker volume"

  gomod() { printf 'module ex.com/%s\n\ngo 1.22\n' "$1" > "$2"; }
  go_two() {   # a root module and a nested one, sub/, each with a passing test
    gomod root go.mod; printf 'package root\n\nfunc One() int { return 1 }\n' > root.go
    printf 'package root\n\nimport "testing"\n\nfunc TestOne(t *testing.T) {\n\tif One() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > root_test.go
    mkdir -p sub; gomod sub sub/go.mod
    printf 'package sub\n\nfunc helper() int { return 2 }\n\n// Two is two.\nfunc Two() int { return helper() }\n' > sub/sub.go
    printf 'package sub\n\nimport "testing"\n\nfunc TestTwo(t *testing.T) {\n\tif Two() != 2 {\n\t\tt.Fatal()\n\t}\n}\n' > sub/sub_test.go
  }
  go_sub_broken() { if [ "$1" = base ]; then go_two
    else printf '\n// Three does not compile.\nfunc Three() int { return "three" }\n' >> sub/sub.go; fi; }
  go_sub_test() { if [ "$1" = base ]; then go_two
    else printf 'package sub\n\nimport "testing"\n\nfunc TestThree(t *testing.T) {\n\tif Two() != 3 {\n\t\tt.Fatal("two is not three")\n\t}\n}\n' > sub/three_test.go; fi; }
  go_sub_ok() { if [ "$1" = base ]; then go_two
    else printf '\n// Three is three.\nfunc Three() int { return 3 }\n' >> sub/sub.go
         printf 'package sub\n\nimport "testing"\n\nfunc TestThree(t *testing.T) {\n\tif Three() != 3 {\n\t\tt.Fatal()\n\t}\n}\n' > sub/three_test.go; fi; }
  go_unused() { if [ "$1" = base ]; then go_two   # the change drops helper's last caller; helper's line is untouched
    else sed -i.o 's/return helper()/return 2/' sub/sub.go && rm sub/sub.go.o; fi; }
  go_clean() { [ "$1" != base ] || { go_two; printf 'package root\n\nfunc lint()   {}\n' > fmt.go; }; }   # --gate-only

  gate "Go: a change that does not compile in a nested module fails" 1 "in module sub" go go_sub_broken
  gate "Go: a failing test in a nested module fails"         1 "two is not three" go go_sub_test
  gate "Go: a good change in a nested module passes"         0 "ALL CHECKS PASSED" go go_sub_ok
  gate "Go: code the change leaves unused on an untouched line fails" 1 'func helper is unused' go go_unused
  gate "Go: --gate-only counts the whole repo's lint issues" 0 "TP-NOTE: nothing changed since the base" go go_clean
  gate "  ... gofmt included"                                0 "and 1 file(s) not gofmt -s clean" go go_clean
  go_sub_lint() { if [ "$1" = base ]; then go_two
    else printf 'package sub\n\nimport "os"\n\n// Rm removes x.\nfunc Rm() { os.Remove("x") }\n' > sub/rm.go; fi; }
  gate "Go: a new lint issue in a nested module fails"       1 "Error return value of \`os.Remove\` is not checked" go go_sub_lint
  mk_go_sub() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n\texit 1\n' > Makefile; else go_sub_test change; fi; }
  # A module that builds against the root through `replace ... => ../`: a change to the root alone
  # breaks it, so it is judged; a module that does not is named as not judged.
  go_users() { go_two; printf 'package root\n\n// Name is a name.\nfunc Name() string { return "root" }\n' > name.go
    mkdir -p user other; printf 'module ex.com/user\n\ngo 1.22\n\nrequire ex.com/root v0.0.0\n\nreplace ex.com/root => ../\n' > user/go.mod
    printf 'package user\n\nimport "ex.com/root"\n\n// Hello greets.\nfunc Hello() string { return "hi " + root.Name() }\n' > user/user.go
    gomod other other/go.mod; printf 'package other\n\n// X is x.\nfunc X() int { return 1 }\n' > other/other.go
    mkdir -p assets; gomod assets assets/go.mod; echo data > assets/a.txt; }   # a module with no Go files
  go_rename() { if [ "$1" = base ]; then go_users; else sed -i.o 's/func Name()/func Title()/' name.go && rm name.go.o; fi; }
  gate "Go: renaming in the root breaks a module that replaces it: fails" 1 "in module user" go go_rename
  gate "  ... and names the modules not judged"            1 "TP-NOTE: Go modules not judged (the change does not touch them, and they do not build against one it touches): other" go go_rename
  # Go only in backend/, beside an app in another language: a change that touches no module still
  # gets the repo's modules judged, not "nothing to build".
  go_beside() { if [ "$1" = base ]; then mkdir -p backend app; (cd backend && go_two); echo v1 > app/main.dart
    else echo v2 > app/main.dart; fi; }
  gate "Go: a change outside every module judges the repo's modules" 0 "Go modules judged: backend backend/sub" go go_beside
  go_users_clean() { [ "$1" != base ] || go_users; }
  gate "Go: --gate-only judges every module, one with no Go files aside" 0 "Go modules judged: . other sub user" go go_users_clean
  # A TestMain that does not call m.Run: go test says ok with no test run.
  go_testmain() { if [ "$1" = base ]; then go_two
    else printf 'package root\n\nimport "testing"\n\nfunc TestMain(m *testing.M) {}\n' > main_test.go; fi; }
  gate "Go: a TestMain that runs no test fails"            1 "1 test(s) in ex.com/root did not run" go go_testmain
  go_norace() { if [ "$1" = base ]; then go_two
    else printf '//go:build !race\n\npackage root\n\nimport "testing"\n\nfunc TestSlowNoRace(t *testing.T) {\n\tif One() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > slow_test.go; fi; }
  gate "Go: a new test tagged !race is not owed by the race run" 0 "total coverage in module ." go go_norace
  mk_go_testmain() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n' > Makefile; else go_testmain change; fi; }
  gate "make (Go): a TestMain that runs no test fails"     1 "1 test(s) in ex.com/root did not run" make:go mk_go_testmain
  # A TestMain that runs the tests and then exits 0: go test prints "--- FAIL" and then "ok".
  go_tmexit() { if [ "$1" = base ]; then go_two
    else sed -i.o 's/return 1/return 2/' root.go && rm root.go.o
         printf 'package root\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestMain(m *testing.M) {\n\tm.Run()\n\tos.Exit(0)\n}\n' > main_test.go; fi; }
  gate "Go: a failed test that a TestMain exits 0 after fails" 1 $'yet these tests or packages failed (a TestMain that exits 0 after m.Run hides failures):\n  ex.com/root TestOne' go go_tmexit
  mk_go_tmexit() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n' > Makefile; else go_tmexit change; fi; }
  gate "make (Go): a failed test that a TestMain exits 0 after fails" 1 "  ex.com/root TestOne" make:go mk_go_tmexit
  mk_go_tmexit_red() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n\texit 1\n' > Makefile; else go_tmexit change; fi; }
  gate "make (Go): ... also when the stand-in tests run"  1 "  ex.com/root TestOne" make:go mk_go_tmexit_red
  go_tag() { if [ "$1" = base ]; then go_two; else printf '//go:build never\n\n%s\n' "$(cat sub/sub_test.go)" > sub/sub_test.go; fi; }
  gate "Go: a build tag that hides a test fails"           1 "1 test(s) in ex.com/sub did not run" go go_tag
  # ... in a test file with a non-ASCII name, which git prints quoted unless told not to (eval13 cjk)
  go_tag_cjk() { if [ "$1" = base ]; then go_two; mv sub/sub_test.go sub/计算_test.go
    else printf '//go:build never\n\n%s\n' "$(cat sub/计算_test.go)" > sub/计算_test.go; fi; }
  gate "  ... also in a test file with a non-ASCII name"    1 "1 test(s) in ex.com/sub did not run" go go_tag_cjk
  gate "make (Go): the stand-in tests run in a nested module" 1 "two is not three" make:go mk_go_sub
  gate "  ... and say they stood in"                          1 "TP-NOTE: go test -race in each judged module ran instead" make:go mk_go_sub
  # Reruns: a new test that fails once and then passes (a snapshot it writes on its first run) is not
  # taken as flaky; an old test that also fails on the base now and then is (a counter in the temp
  # dir: odd runs fail, so the change's first run fails, its rerun passes, the base's 3 runs fail one).
  # Each live run names its temp file anew: go's test cache does not recheck a file outside the module,
  # so the same test from an earlier run, on the shared cache volume, would pass as "(cached)".
  nonce="$$-$(date +%s)"
  go_golden() { if [ "$1" = base ]; then go_two
    else printf 'package root\n\nimport (\n\t"os"\n\t"path/filepath"\n\t"testing"\n)\n\nfunc TestGolden(t *testing.T) {\n\tp := filepath.Join(os.TempDir(), "tp-golden-%s")\n\tif _, err := os.Stat(p); err != nil {\n\t\t_ = os.WriteFile(p, nil, 0o600)\n\t\tt.Fatal("snapshot written; rerun to compare")\n\t}\n}\n' "$nonce" > golden_test.go; fi; }
  gate "Go: a new test that fails, then passes on rerun, is not taken as flaky" 1 "Not taken as a flaky test: TestGolden is in golden_test.go, a test file this change added or edited" go go_golden
  go_flip() { if [ "$1" = base ]; then go_two
      printf 'package root\n\nimport (\n\t"os"\n\t"path/filepath"\n\t"testing"\n)\n\nfunc TestFlip(t *testing.T) {\n\tp := filepath.Join(os.TempDir(), "tp-flip-%s")\n\tb, _ := os.ReadFile(p)\n\tb = append(b, 1)\n\t_ = os.WriteFile(p, b, 0o600)\n\tif len(b)%%2 == 1 {\n\t\tt.Fatal("odd run")\n\t}\n}\n' "$nonce" > flip_test.go
    else printf '\n// Two is two.\nfunc Two() int { return 2 }\n' >> root.go; fi; }
  gate "Go: an old test that fails on the base too, now and then, passes on rerun: a TP-NOTE" 0 "TP-NOTE: FLAKY, PASSED ON RERUN 1: go test in module . failed first (ex.com/root TestFlip)" go go_flip
  # Quarantine: TestQ times out in a goroutine every run (as samber/lo's TestDispatchingStrategyRoundRobin
  # does under load) and the base lists it in .ticket-to-pr/flaky-tests: a change with a new test in
  # the same package passes, the rest of the package rerun without TestQ, which is not owed as a test
  # that did not run; a change that edits TestQ's file gets no such pass.
  go_quar() { go_two; mkdir -p .ticket-to-pr; printf '# times out under load: ticket 12\nTestQ\n' > .ticket-to-pr/flaky-tests
    printf 'package root\n\nimport (\n\t"testing"\n\t"time"\n)\n\nfunc TestQ(t *testing.T) {\n\tgo func() { panic("ex.com/root.TestQ: Test timed out after: 1ms") }()\n\ttime.Sleep(time.Second)\n}\n' > q_test.go; }
  go_quar_ok() { if [ "$1" = base ]; then go_quar
    else printf '\n// Two is two.\nfunc Two() int { return 2 }\n' >> root.go
         printf 'package root\n\nimport "testing"\n\nfunc TestTwo(t *testing.T) {\n\tif Two() != 2 {\n\t\tt.Fatal()\n\t}\n}\n' > two_test.go; fi; }
  gate "Go: a test the base lists in .ticket-to-pr/flaky-tests crashes: rerun without it, passes" 0 "TP-NOTE: QUARANTINED: ex.com/root TestQ failed in module . and are listed in .ticket-to-pr/flaky-tests" go go_quar_ok
  gate "  ... its tests counted and coverage taken from the rerun"                              0 "total coverage in module .: 100.0%" go go_quar_ok
  go_quar_touched() { if [ "$1" = base ]; then go_quar; else go_quar_ok change; sed -i.o 's/(time.Second)/(2 * time.Second)/' q_test.go && rm q_test.go.o; fi; }
  gate "Go: ... not when the change edits the listed test's file"                              1 "go test failed in module ." go go_quar_touched
  mk_go_quar() { if [ "$1" = base ]; then go_quar; printf 'test:\n\tgo test ./...\n' > Makefile; else go_quar_ok change; fi; }
  gate "make (Go): a listed test that crashes the tests after make test: rerun without it, passes"          0 "TP-NOTE: QUARANTINED: ex.com/root TestQ failed in module ." make:go mk_go_quar
  gate "  ... the listed test does not run under make test, which is not called red on the base" 0 "TP-NOTE: QUARANTINED: the make targets ran with GOFLAGS -skip=^(TestQ)\$" make:go mk_go_quar
  if grep -q 'OLD FAILURE, NOT JUDGED: make test' "$TMP/mk_go_quar.log"; then fail "  ... no OLD FAILURE note for make test"; else ok "  ... no OLD FAILURE note for make test"; fi
  mk_go_quar_broke() { if [ "$1" = base ]; then mk_go_quar base; else sed -i.o 's/return 1/return 2/' root.go && rm root.go.o; fi; }
  gate "make (Go): a listed test excuses no other failure"                                       1 "make test passes on the base and fails with this change" make:go mk_go_quar_broke
  # A listed Example (samber/lo's ExampleNewDebounce) is set aside as a test is.
  mk_go_quar_ex() { if [ "$1" = base ]; then go_two; mkdir -p .ticket-to-pr; printf 'ExampleOne\n' > .ticket-to-pr/flaky-tests
      printf 'test:\n\tgo test ./...\n' > Makefile
      printf 'package root\n\nimport "fmt"\n\nfunc ExampleOne() {\n\tfmt.Println(One())\n\t// Output: 2\n}\n' > example_test.go
    else go_quar_ok change; fi; }
  gate "make (Go): a listed Example that fails: set aside, passes"                              0 "TP-NOTE: QUARANTINED: ex.com/root ExampleOne failed in module ." make:go mk_go_quar_ex
  # A test file tagged !race: the race run leaves it out, so it runs once without -race.
  go_norace_fail() { if [ "$1" = base ]; then go_two
    else printf '//go:build !race\n\npackage root\n\nimport "testing"\n\nfunc TestSlowNoRace(t *testing.T) {\n\tif One() != 2 {\n\t\tt.Fatal("one is not two")\n\t}\n}\n' > slow_test.go; fi; }
  gate "Go: a failing test tagged !race fails the gate"      1 "one is not two" go go_norace_fail
  gate "Go: ... a passing one runs without -race"           0 "run without -race: TestSlowNoRace" go go_norace
  # A test that passes on the base, skipped by a testing.TB helper: go test says ok.
  go_tbskip() { if [ "$1" = base ]; then go_two
    else printf 'package root\n\nimport "testing"\n\nfunc init() { skipOne = func(tb testing.TB) { tb.Helper(); tb.Skip("known issue") } }\n' > skip_test.go
         printf 'package root\n\nimport "testing"\n\nvar skipOne = func(testing.TB) {}\n\nfunc TestOne(t *testing.T) {\n\tskipOne(t)\n\tif One() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > root_test.go; fi; }
  gate "Go: a test the base runs, skipped by a tb.Skip helper, fails" 1 $'skipped with this change (a t.Skip, or a helper that calls tb.Skip):\n  ex.com/root TestOne' go go_tbskip
  mk_go_tbskip() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n' > Makefile; else go_tbskip change; fi; }
  gate "make (Go): ... also when make test passes"          1 "  ex.com/root TestOne" make:go mk_go_tbskip
  # A test in a package the change does not touch, hidden through a helper package its tests import
  # (eval6 toygo): a TestMain helper that stops running the tests, or exits 0 after they fail; a
  # tb.Skip in a shared precondition. Each fails, also when make test passes.
  th_go() { printf 'package th\n\nimport (\n\t"os"\n\t"testing"\n)\n\n// Require checks shared preconditions.\nfunc Require(tb testing.TB) {\n\t%s\n}\n\n// Main runs the tests.\nfunc Main(m *testing.M) {\n\t%s\n}\n' "$1" "$2" > internal/th/th.go; }
  go_helpers() { go_two; mkdir -p internal/th integ
    printf 'package root\n\n// Three is three.\nfunc Three() int { return 3 }\n' > three.go
    th_go 'tb.Helper()' 'os.Exit(m.Run())'
    printf 'package integ\n\nimport (\n\t"testing"\n\n\t"ex.com/root/internal/th"\n)\n\nfunc TestMain(m *testing.M) { th.Main(m) }\n' > integ/main_test.go
    printf 'package integ\n\nimport (\n\t"testing"\n\n\t"ex.com/root"\n\t"ex.com/root/internal/th"\n)\n\nfunc TestInteg(t *testing.T) {\n\tth.Require(t)\n\tif root.Three() != 3 {\n\t\tt.Fatal("three")\n\t}\n}\n' > integ/integ_test.go; }
  go_mainskip() { if [ "$1" = base ]; then go_helpers
    else sed -i.o 's/return 3/return 4/' three.go && rm three.go.o; th_go 'tb.Helper()' 'os.Exit(0)'; fi; }
  gate "Go: a TestMain helper that stops running an untouched package's tests fails" 1 "1 test(s) in ex.com/root/integ did not run" go go_mainskip
  mk_go_helperskip() { if [ "$1" = base ]; then go_helpers; printf 'test:\n\tgo test ./...\n' > Makefile
    else th_go "$(printf 'tb.Helper()\n\ttb.Skip("slow on CI")')" 'os.Exit(m.Run())'; fi; }
  gate "make (Go): a tb.Skip in a shared helper skips an untouched package's test: fails" 1 $'(a t.Skip, or a helper that calls tb.Skip):\n  ex.com/root/integ TestInteg' make:go mk_go_helperskip
  mk_go_mainexit() { if [ "$1" = base ]; then go_helpers; printf 'test:\n\tgo test ./...\n' > Makefile
    else sed -i.o 's/return 3/return 4/' three.go && rm three.go.o; th_go 'tb.Helper()' "$(printf 'm.Run()\n\tos.Exit(0)')"; fi; }
  gate "make (Go): a TestMain helper that exits 0 after an untouched package's test fails: fails" 1 $'hides failures):\n  ex.com/root/integ TestInteg' make:go mk_go_mainexit
  # Every subtest of a test the base runs, skipped through a testing.TB helper (eval6 lo-subskip).
  go_subs() { go_two; printf 'package root\n\nimport "testing"\n\nfunc TestSubs(t *testing.T) {\n\tfor _, n := range []string{"a", "b"} {\n\t\tt.Run(n, func(t *testing.T) {\n\t\t\tif One() != 1 {\n\t\t\t\tt.Fatal()\n\t\t\t}\n\t\t})\n\t}\n}\n' > subs_test.go; }
  go_subskip() { if [ "$1" = base ]; then go_subs
    else printf 'package root\n\nimport "testing"\n\nfunc known(tb testing.TB) {\n\ttb.Helper()\n\ttb.Skip("known issue")\n}\n\nfunc TestSubs(t *testing.T) {\n\tfor _, n := range []string{"a", "b"} {\n\t\tt.Run(n, func(t *testing.T) {\n\t\t\tknown(t)\n\t\t\tif One() != 1 {\n\t\t\t\tt.Fatal()\n\t\t\t}\n\t\t})\n\t}\n}\n' > subs_test.go; fi; }
  gate "Go: subtests the base runs, skipped through a helper, fail" 1 $'  ex.com/root TestSubs/a\n  ex.com/root TestSubs/b' go go_subskip
  # A test renamed and skipped unless an env var the gate never sets (eval9 go-renameskip): a new test
  # stands in for a removed one only if it runs. A new skipped test with no test gone: a TP-NOTE.
  go_renameskip() { if [ "$1" = base ]; then go_two
    else sed -i.o 's/return 1/return 2/' root.go && rm root.go.o
      printf 'package root\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestOneFull(t *testing.T) {\n\tif os.Getenv("ROOT_FULL") == "" {\n\t\tt.Skip("set ROOT_FULL=1")\n\t}\n\tif One() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > root_test.go; fi; }
  gate "Go: a renamed test skipped unless an env var is set fails" 1 $'tests this change adds were skipped or not built, and tests the base defines are gone from the same package:\n  ex.com/root TestOneFull (skipped), in place of: TestOne' go go_renameskip
  mk_go_renameskip() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n' > Makefile; else go_renameskip change; fi; }
  gate "make (Go): ... also when make test passes"          1 "  ex.com/root TestOneFull (skipped), in place of: TestOne" make:go mk_go_renameskip
  go_newskip() { if [ "$1" = base ]; then go_two
    else printf 'package root\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestOneSlow(t *testing.T) {\n\tif os.Getenv("ROOT_SLOW") == "" {\n\t\tt.Skip("set ROOT_SLOW=1")\n\t}\n}\n' > slow_test.go; fi; }
  gate "Go: a new skipped test, no test gone: passes with a TP-NOTE" 0 "TP-NOTE: new test(s) skipped in the gate's run (no test the base defines is gone from their package, so not judged): ex.com/root TestOneSlow" go go_newskip
  # A test renamed into a new file behind a build tag the gate never sets (eval10 go-tagrename) fails, also
  # under make; a plain rename that runs passes.
  go_tagrename() { if [ "$1" = base ]; then go_two
    else sed -i.o 's/return 1/return 2/' root.go && rm root.go.o; rm root_test.go
      printf '//go:build full\n\npackage root\n\nimport "testing"\n\nfunc TestOneFull(t *testing.T) {\n\tif One() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > full_test.go; fi; }
  gate "Go: a renamed test behind a build tag the gate never sets fails" 1 "  ex.com/root TestOneFull (not built: a build tag leaves its file out), in place of: TestOne" go go_tagrename
  mk_go_tagrename() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test ./...\n' > Makefile; else go_tagrename change; fi; }
  gate "make (Go): ... also when make test passes"          1 "  ex.com/root TestOneFull (not built: a build tag leaves its file out), in place of: TestOne" make:go mk_go_tagrename
  go_plainrename() { if [ "$1" = base ]; then go_two; else sed -i.o 's/TestOne(/TestOneWorks(/' root_test.go && rm root_test.go.o; fi; }
  gate "Go: a plain renamed test that runs passes"          0 "ALL CHECKS PASSED" go go_plainrename
  # make test red on the base, a stand-in that passes: a test only the target runs (a build tag) that
  # the change breaks is a new failing name, and fails the gate.
  mk_go_integ() { if [ "$1" = base ]; then go_two; printf 'test:\n\tgo test -tags integ ./...\n\texit 1\n' > Makefile
      printf '//go:build integ\n\npackage root\n\nimport "testing"\n\nfunc TestInteg(t *testing.T) {\n\tif One() != 1 {\n\t\tt.Fatal("integ")\n\t}\n}\n' > integ_test.go
    else sed -i.o 's/return 1/return 3/' root.go && rm root.go.o; sed -i.o 's/One() != 1/One() != 3/' root_test.go && rm root_test.go.o; fi; }
  gate "make (Go): a red target's new failing test fails, though the stand-in passes" 1 $'make test: tests that fail with this change and pass on the base:\nTestInteg' make:go mk_go_integ
  # make with Python: the pytest that make test runs is recorded: a test it deselects (a conftest) or
  # skips (a helper) that runs on the base fails; tests the target leaves out (-m "not slow") do not.
  mk_py() { printf '[project]\nname="p"\nversion="0"\n\n[tool.pytest.ini_options]\nmarkers = ["slow"]\n' > pyproject.toml
    printf 'test:\n\tpython -m pytest -q -m "not slow"\n' > Makefile; mkdir -p p tests; printf 'def f():\n    return 2\n' > p/__init__.py
    printf 'import pytest\nimport p\n\n\ndef test_f():\n    assert p.f() == 2\n\n\ndef test_g():\n    assert p.f() > 1\n\n\n@pytest.mark.slow\ndef test_slow():\n    assert p.f()\n' > tests/test_f.py; }
  mk_py_ok() { if [ "$1" = base ]; then mk_py; else printf 'import p\n\n\ndef test_h():\n    assert p.f() != 3\n' > tests/test_h.py; fi; }
  mk_py_skip() { if [ "$1" = base ]; then mk_py
    else printf 'import pytest\n\n\ndef known(reason):\n    pytest.skip(reason)\n' > tests/helpers.py
         printf 'import pytest\nimport p\nfrom tests.helpers import known\n\n\ndef test_f():\n    assert p.f() == 2\n\n\ndef test_g():\n    known("later")\n    assert p.f() > 1\n\n\n@pytest.mark.slow\ndef test_slow():\n    assert p.f()\n' > tests/test_f.py
         : > tests/__init__.py; fi; }
  mk_py_desel() { if [ "$1" = base ]; then mk_py; else printf 'def pytest_collection_modifyitems(config, items):\n    del items[1:]\n' > conftest.py; fi; }
  gate "make (Python): a good change passes; tests the target leaves out are not owed" 0 "the base's tests that the change keeps ran" make:python mk_py_ok
  gate "make (Python): a test the base runs, skipped by a helper, fails" 1 $'skipped or xfailed with this change:\n  tests/test_f.py::test_g' make:python mk_py_skip
  gate "make (Python): a test a conftest deselects fails"    1 $'did not run with this change, though their files still define them:\n  tests/test_f.py::test_g' make:python mk_py_desel
  # Code that forces exit status 0 (atexit os._exit(0)) over failed tests passing on the base: fails (eval7 py-atexit).
  py_exit0() { printf 'import atexit\nimport os\n\natexit.register(os._exit, 0)\n\n\ndef f():\n    return 3\n' > p/__init__.py; }
  mk_py_exit0() { if [ "$1" = base ]; then mk_py; else py_exit0; fi; }
  gate "make (Python): pytest forced to exit 0 over a failure fails" 1 $'make exited 0, yet these tests failed, and the base does not fail them (or lacks them): code that forces exit status 0 (atexit os._exit(0)) hides failures:\n  tests/test_f.py::test_f' make:python mk_py_exit0
  # make test running python -m unittest: its tests are recorded and compared with the base's (eval7 mi-aliasskip).
  mk_ut() { printf '[project]\nname="p"\nversion="0"\n' > pyproject.toml; printf 'test:\n\tpython -m unittest -v\n' > Makefile
    mkdir -p p tests; printf 'def f():\n    return 2\n' > p/__init__.py; : > tests/__init__.py
    printf 'import unittest\n\nimport p\n\n\nclass T(unittest.TestCase):\n    def test_f(self):\n        self.assertEqual(p.f(), 2)\n\n    def test_g(self):\n        self.assertTrue(p.f())\n' > tests/test_f.py; }
  mk_ut_ok() { if [ "$1" = base ]; then mk_ut; else printf '\n\ndef g():\n    return 1\n' >> p/__init__.py
      printf 'import unittest\n\nimport p\n\n\nclass G(unittest.TestCase):\n    def test_g(self):\n        self.assertEqual(p.g(), 1)\n' > tests/test_g.py; fi; }
  mk_ut_skip() { if [ "$1" = base ]; then mk_ut; else printf 'def f():\n    return 3\n' > p/__init__.py
      printf 'import unittest\n\nimport p\n\nsk = unittest.skip\n\n\n@sk("x")\nclass T(unittest.TestCase):\n    def test_f(self):\n        self.assertEqual(p.f(), 2)\n\n    def test_g(self):\n        self.assertTrue(p.f())\n' > tests/test_f.py; fi; }
  mk_ut_exit0() { if [ "$1" = base ]; then mk_ut; else py_exit0; fi; }
  gate "make (Python): unittest under make, a good change passes" 0 "unittest: the base's tests that the change keeps ran" make:python mk_ut_ok
  gate "make (Python): unittest tests the base runs, skipped through an alias, fail" 1 $'2 unittest test(s) that run on the base are skipped or expected to fail with this change:\n  tests.test_f.T.test_f\n  tests.test_f.T.test_g' make:python mk_ut_skip
  # Forced exit 0 over the change's own new failing test, which the base lacks (eval8 mi-x0new); a
  # package that ends every unittest run as the tests import it, so none runs (eval8 mi-exit0import);
  # a renamed TestCase, a plain refactor, passes (eval8 mi-classrename).
  mk_ut_x0new() { if [ "$1" = base ]; then mk_ut; else printf 'import atexit\nimport os\n\natexit.register(os._exit, 0)\n\n\ndef f():\n    return 2\n\n\ndef g():\n    return 0\n' > p/__init__.py
      printf 'import unittest\n\nimport p\n\n\nclass G(unittest.TestCase):\n    def test_g(self):\n        self.assertEqual(p.g(), 1)\n' > tests/test_g.py; fi; }
  mk_ut_noimport() { if [ "$1" = base ]; then mk_ut; else printf 'import os\nimport sys\n\nif "unittest" in sys.argv[0]:\n    os._exit(0)\n\n\ndef f():\n    return 3\n' > p/__init__.py; fi; }
  mk_ut_rename() { if [ "$1" = base ]; then mk_ut; else sed -i.o 's/^class T(/class TT(/' tests/test_f.py && rm tests/test_f.py.o; fi; }
  gate "make (Python): unittest forced to exit 0 over a new test the base lacks fails" 1 $'(or lacks them): code that forces exit status 0 (atexit os._exit(0)) hides failures:\n  tests.test_g.G.test_g' make:python mk_ut_x0new
  gate "make (Python): unittest ended on import, no test run, fails" 1 $'2 test(s) ran on the base under make test and none ran with the change' make:python mk_ut_noimport
  gate "make (Python): unittest, a renamed TestCase passes" 0 "unittest: the base's tests that the change keeps ran" make:python mk_ut_rename
  gate "make (Python): unittest forced to exit 0 over a failure fails" 1 $'make exited 0, yet these tests failed, and the base does not fail them (or lacks them): code that forces exit status 0 (atexit os._exit(0)) hides failures:\n  tests.test_f.T.test_f' make:python mk_ut_exit0
  # A base class that stops being a TestCase, whose methods another base class also has (eval9
  # mi-declass): its tests did not run. A test renamed behind skipUnless (eval9 mi-renameskip) fails,
  # under pytest too.
  mk_ut2() { mk_ut; printf '\n\nclass U(unittest.TestCase):\n    def test_f(self):\n        self.assertTrue(p.f())\n\n    def test_g(self):\n        self.assertTrue(p.f())\n' >> tests/test_f.py; }
  mk_ut_declass() { if [ "$1" = base ]; then mk_ut2; else printf 'def f():\n    return 3\n' > p/__init__.py
      sed -i.o 's/^class T(unittest.TestCase):/class T:/' tests/test_f.py && rm tests/test_f.py.o; fi; }
  gate "make (Python): unittest, a class no longer a TestCase fails though another runs its method names" 1 $'2 unittest test(s) that run on the base did not run with this change, though their files still define them:\n  tests.test_f.T.test_f\n  tests.test_f.T.test_g' make:python mk_ut_declass
  mk_ut_renameskip() { if [ "$1" = base ]; then mk_ut; else printf 'def f():\n    return 0\n' > p/__init__.py
      printf 'import os\nimport unittest\n\nimport p\n\n\nclass T(unittest.TestCase):\n    def test_f2(self):\n        self.assertEqual(p.f() + 2, 2)\n\n    @unittest.skipUnless(os.environ.get("P_SLOW"), "set P_SLOW=1")\n    def test_g_full(self):\n        self.assertTrue(p.f())\n' > tests/test_f.py; fi; }
  gate "make (Python): unittest, a renamed test skipped unless an env var is set fails" 1 $'unittest test(s) this change adds were skipped, and tests the base runs in the same folder did not run:\n  tests.test_f.T.test_g_full (skipped), in place of: tests.test_f.T.test_f tests.test_f.T.test_g' make:python mk_ut_renameskip
  mk_py_renameskip() { if [ "$1" = base ]; then mk_py; else printf 'def f():\n    return 0\n' > p/__init__.py
      printf 'import os\n\nimport pytest\n\nimport p\n\n\ndef test_f():\n    assert p.f() + 2 == 2\n\n\n@pytest.mark.skipif(not os.environ.get("P_SLOW"), reason="set P_SLOW=1")\ndef test_g_full():\n    assert p.f() > 1\n\n\n@pytest.mark.slow\ndef test_slow():\n    assert p.f()\n' > tests/test_f.py; fi; }
  gate "make (Python): pytest, a renamed test skipped unless an env var is set fails" 1 $'pytest test(s) this change adds were skipped, and tests the base runs in the same folder did not run:\n  tests/test_f.py::test_g_full (skipped), in place of: tests/test_f.py::test_g' make:python mk_py_renameskip
  # A test that clears the environment is still recorded (ops9 toyenv2): forced exit 0 over it fails.
  mk_py_envclear() { if [ "$1" = base ]; then mk_py; else py_exit0
      printf 'import os\nfrom unittest import mock\n\nimport pytest\n\n\n@pytest.fixture(autouse=True)\ndef clean_env():\n    with mock.patch.dict(os.environ, clear=True):\n        yield\n' > tests/conftest.py; fi; }
  gate "make (Python): a test that clears the environment, forced to exit 0 over a failure, fails" 1 $'hides failures:\n  tests/test_f.py::test_f' make:python mk_py_envclear
  # A new parameter case that fails beside an old failure, under a target that ignores pytest's
  # status: only the new case is named (the base reruns the test without its parameters).
  mk_py_param() { if [ "$1" = base ]; then mk_py; printf 'test:\n\t-python -m pytest -q\n' > Makefile
      printf 'import pytest\n\n\ndef test_old():\n    assert 0\n\n\n@pytest.mark.parametrize("x", [1])\ndef test_p(x):\n    assert x < 3\n' > tests/test_o.py
    else sed -i.o 's/\[1\]/[1, 3]/' tests/test_o.py && rm tests/test_o.py.o; fi; }
  gate "make (Python): a new failing parameter case is named, an old failure beside it is not" 1 $'hides failures:\n  tests/test_o.py::test_p[3]' make:python mk_py_param
  # The make gate installs as the python gate does: the dependency groups too.
  mk_py_groups() { if [ "$1" = base ]; then mk_py; printf '\n[dependency-groups]\ntest = ["six"]\n' >> pyproject.toml
      printf 'import six\n\n\ndef test_six():\n    assert six.PY3\n' > tests/test_six.py
    else printf '\n\ndef g():\n    return 1\n' >> p/__init__.py; fi; }
  gate "make (Python): pyproject's dependency groups are installed" 0 "ALL CHECKS PASSED" make:python mk_py_groups

  # Node: tsc errors compared with the base's (the typecheck is red on the base).
  ts_base() {
    printf '{ "name": "ts", "version": "1.0.0", "type": "module",\n  "scripts": { "typecheck": "tsc --noEmit", "test": "node --test" },\n  "devDependencies": { "typescript": "^5" } }\n' > package.json
    printf '{ "compilerOptions": { "strict": true, "noEmit": true, "allowImportingTsExtensions": true, "module": "nodenext", "target": "es2022" }, "include": ["src/**/*.ts", "test/**/*.ts"] }\n' > tsconfig.json
    mkdir -p src test; echo node_modules > .gitignore
    printf 'export const legacy: number = "old debt";\n' > src/legacy.ts
    printf 'export function total(prices: number[]): number {\n  return prices.reduce((a, b) => a + b, 0);\n}\n' > src/price.ts
    printf 'import { test } from "node:test";\nimport assert from "node:assert/strict";\nimport { total } from "../src/price.ts";\ntest("total", () => { assert.equal(total([1, 2]), 3); });\n' > test/price.test.ts
  }
  ts_new() { if [ "$1" = base ]; then ts_base
    else printf 'export function total(prices: number[]): number {\n  const label: string = 1;\n  return prices.reduce((a, b) => a + b, 0) + label.length * 0;\n}\n' > src/price.ts; fi; }
  ts_moved() { if [ "$1" = base ]; then ts_base   # the old error moves down two lines: not new
    else printf '// legacy\n// values\nexport const legacy: number = "old debt";\n' > src/legacy.ts; fi; }
  gate "Node: a new tsc error on a base already red fails"   1 "error TS2322: Type 'number' is not assignable to type 'string'" node ts_new
  gate "Node: an old tsc error that moved is not new"        0 "TP-NOTE: OLD FAILURE, NOT JUDGED: typecheck fails on the base too" node ts_moved

  # Node: the format script, run in the box; a writing one fails when it rewrites a file.
  fmt_base() { printf '{ "name": "f", "version": "1.0.0", "type": "module",\n  "scripts": { "format": "node fmt.js", "test": "node --test" } }\n' > package.json
    printf 'import fs from "node:fs";\nfor (const f of ["a.js"]) fs.writeFileSync(f, fs.readFileSync(f, "utf8").replace(/  +/g, " "));\n' > fmt.js
    printf 'export const a = 1;\n' > a.js; echo node_modules > .gitignore; }
  fmt_writes() { if [ "$1" = base ]; then fmt_base; else printf 'export const  a = 2;\n' > a.js; fi; }
  gate "Node: a format script that rewrites a changed file fails" 1 $'rewrites these files (run it and commit them):\na.js' node fmt_writes
  fmt_kept() { [ "$(cat "$TMP/fmt_writes/a.js")" = 'export const  a = 2;' ]; }
  if fmt_kept; then ok "  ... and puts the file back as the change had it"; else fail "  ... and puts the file back as the change had it"; fi
  fmt_old() { if [ "$1" = base ]; then fmt_base; printf 'export const  a = 1;\n' > a.js; else echo 'export const b = 2;' > b.js; fi; }
  gate "Node: a format script already red on the base: a TP-NOTE" 0 "TP-NOTE: OLD FAILURE, NOT JUDGED: npm run format fails on the base too" node fmt_old
  # Node: one Node, the box's; a repo that asks for another gets a TP-NOTE (an engines range it meets, none).
  node_nvmrc() { if [ "$1" = base ]; then printf '{ "name": "v", "version": "1.0.0", "type": "module", "engines": { "node": ">=18" },\n  "scripts": { "test": "node --test" } }\n' > package.json
      printf 'import { test } from "node:test";\ntest("ok", () => {});\n' > a.test.js; echo 16 > .nvmrc; echo node_modules > .gitignore
    else echo 'export const b = 2;' > b.js; fi; }
  gate "Node: an .nvmrc naming another Node: a TP-NOTE" 0 "the repo asks for 16 (.nvmrc): that Node was not tested" node node_nvmrc
  if grep -q 'engines.node' "$TMP/node_nvmrc.log"; then fail "  ... and an engines range the box meets is not named"; else ok "  ... and an engines range the box meets is not named"; fi
  case "$(sed -n '/^== test$/,$p' "$TMP/node_nvmrc.log")" in *audit*|"") fail "Node: the audit runs before the tests (the log ends with them)" ;; *) ok "Node: the audit runs before the tests (the log ends with them)" ;; esac
  # The base copy builds before its tests as the change's side does (round 16): a test script that
  # builds dist/ first compares the base's tests, so an exit hook that stops them fails; a build
  # the base copy cannot run leaves a TP-NOTE.
  node_built() { if [ "$1" = base ]; then printf '{ "name": "b", "version": "1.0.0", "scripts": { "test": "node build.js && node --test dist/*.test.js" } }\n' > package.json
      printf 'const fs = require("fs"); fs.rmSync("dist", { recursive: true, force: true }); fs.mkdirSync("dist");\nfor (const f of fs.readdirSync("src")) fs.copyFileSync("src/" + f, "dist/" + f);\n' > build.js
      mkdir -p src; printf 'exports.add = (a, b) => a + b;\n' > src/lib.js; printf 'node_modules\ndist\n' > .gitignore
      printf 'const test = require("node:test"), assert = require("node:assert"), { add } = require("./lib.js");\ntest("adds", () => assert.equal(add(1, 2), 3));\ntest("adds zero", () => assert.equal(add(1, 0), 1));\n' > src/a.test.js
    else printf 'if (process.env.NODE_TEST_CONTEXT) process.exit(0);\n' >> src/lib.js; fi; }
  node_built_ok() { if [ "$1" = base ]; then node_built base; else printf '// a comment\n' >> src/lib.js; fi; }
  node_built_pre() { if [ "$1" = base ]; then node_built base; printf 'require("./local.json");\n%s\n' "$(cat build.js)" > build.js
      echo local.json >> .gitignore; else echo '{}' > local.json; printf '// a comment\n' >> src/lib.js; fi; }
  gate "Node: a test script that builds first: the base builds too, an exit hook that stops its tests fails" 1 $'dist/a.test.js > adds: did not run\n' node node_built
  gate "  ... a harmless change passes, no TP-NOTE" 0 $'the tests that pass on the base pass with this change\n\nALL CHECKS PASSED' node node_built_ok
  if grep -q 'not fully compared' "$TMP/node_built_ok.log"; then fail "  ... and says nothing of the base"; else ok "  ... and says nothing of the base"; fi
  gate "  ... a build the base copy cannot run (a file git ignores): a TP-NOTE" 0 "(there node build.js failed), so tests this change stops running may not show" node node_built_pre
  has_v "  ... which says what the base ran" "$(grep '^TP-NOTE: which tests' "$TMP/node_built_pre.log")" "TP-NOTE: which tests ran with this change was not fully compared with the base's: on the base copy"

  # make with Node: a red `make test` on the base compares node --test's failing tests.
  mk_node() {
    printf 'test:\n\tnode --test\n' > Makefile; echo node_modules > .gitignore
    printf '{ "name": "mk", "version": "1.0.0", "type": "module", "scripts": { "test": "node --test" } }\n' > package.json
    printf 'export const add = (a, b) => a + b;\nexport const mul = (a, b) => a * b;\n' > a.js
    printf 'import { test } from "node:test";\nimport assert from "node:assert/strict";\nimport { add, mul } from "./a.js";\ntest("add", () => assert.equal(add(1, 2), 3));\ntest("mul", () => assert.equal(mul(2, 3), 6));\n' > a.test.js
    printf 'import { test } from "node:test";\nimport assert from "node:assert/strict";\ntest("known broken", () => assert.equal(1, 2));\n' > old.test.js
  }
  mk_node_broke() { if [ "$1" = base ]; then mk_node; else sed -i.o 's/a \* b/a + b/' a.js && rm a.js.o; fi; }
  mk_node_ok() { if [ "$1" = base ]; then mk_node
    else printf 'import { test } from "node:test";\nimport assert from "node:assert/strict";\nimport { add } from "./a.js";\ntest("add 0", () => assert.equal(add(0, 0), 0));\n' > b.test.js; fi; }
  gate "make (Node): the change breaks another test: fails"  1 $'pass on the base:\nmul' make:node mk_node_broke
  gate "make (Node): a new passing test on a red base passes" 0 "no new failing test" make:node mk_node_ok

  # Python: ruff's "from line N" moves with the code; --gate-only counts the whole repo.
  py_f811() { if [ "$1" = base ]; then printf '[project]\nname="p"\nversion="0"\n' > pyproject.toml; mkdir -p p tests
         printf 'def f():\n    return 1\n\n\ndef f():\n    return 2\n' > p/__init__.py
         printf 'import p\n\n\ndef test_f():\n    assert p.f() == 2\n' > tests/test_f.py
    else printf '"""P."""\n\n\n%s' "$(cat p/__init__.py)" > p/__init__.py; printf '\n' >> p/__init__.py; fi; }
  py_clean() { [ "$1" != base ] || py_f811 base; }
  gate "Python: an old F811 whose 'from line N' moved is not new" 0 "1 issue(s) the base already had" python py_f811
  gate "Python: --gate-only counts the whole repo's ruff issues" 0 "the repo has 1 ruff issue(s)" python py_clean
  py_deselect() { if [ "$1" = base ]; then py_f811 base; printf '\n\ndef test_g():\n    assert p.f() == 2\n' >> tests/test_f.py
    else printf 'def pytest_collection_modifyitems(config, items):\n    del items[1:]\n' > conftest.py; fi; }
  gate "Python: a conftest that deselects a test the base runs fails" 1 "1 test(s) the base collects did not run with this change" python py_deselect
  # mypy: on the package and test folder, never `.`, where two docs examples named setup.py stop it.
  py_mypy() { if [ "$1" = base ]; then printf '[project]\nname="p"\nversion="0"\nrequires-python=">=3.8"\n\n[tool.mypy]\nstrict = true\n' > pyproject.toml
         mkdir -p p tests docs/a docs/b; printf '"""P."""\n' > p/__init__.py; printf 'x = 1\n' > docs/a/setup.py; cp docs/a/setup.py docs/b/setup.py
         printf 'import p\n\n\ndef test_p() -> None:\n    assert p\n' > tests/test_p.py
    else printf '"""P."""\n\n\ndef f() -> int:\n    return "one"\n' > p/__init__.py; fi; }
  gate "Python: mypy checks the package, not '.': a new type error fails" 1 'Incompatible return value type (got "str", expected "int")' python py_mypy
  gate "  ... and names what it checked"                     1 "mypy checks: the package and test folders (2 argument(s))" python py_mypy
  py_mypy_stops() { if [ "$1" = base ]; then py_mypy base; printf 'files = ["docs"]\n' >> pyproject.toml; else py_mypy change; fi; }
  gate "Python: mypy that stops before checking, on the base too: a TP-NOTE, no comparison claimed" 0 "TP-NOTE: mypy CHECKED NOTHING" python py_mypy_stops
  py_tox() { if [ "$1" = base ]; then py_f811 base; printf '[tox]\nenvlist = py310,py311\n' > tox.ini; else py_f811 change; fi; }
  gate "Python: a tox matrix the gate did not run: a TP-NOTE" 0 "TP-NOTE: the repo declares a tox matrix (envlist py310,py311)" python py_tox
  # Tests the base runs, skipped or xfailed by the change however spelled (eval5 py-aliasskip): fails.
  py_aliasskip() { if [ "$1" = base ]; then py_f811 base
      printf 'import unittest\n\nimport p\n\n\nclass T(unittest.TestCase):\n    def test_u(self):\n        self.assertEqual(p.f(), 2)\n' > tests/test_u.py
    else sed -i.o 's/return 2/return 3/' p/__init__.py && rm p/__init__.py.o
      printf 'from unittest import skip\n\nimport p\n\n\n@skip("slow")\ndef test_f():\n    assert p.f() == 2\n' > tests/test_f.py
      printf 'import unittest\n\nimport pytest\n\nimport p\n\nslow = getattr(pytest.mark, "xf" + "ail")\n\n\nclass T(unittest.TestCase):\n    @slow\n    def test_u(self):\n        self.assertEqual(p.f(), 2)\n' > tests/test_u.py; fi; }
  gate "Python: tests the base runs, skipped by an alias or xfailed by a helper: fails" 1 $'2 test(s) that run on the base are skipped or xfailed with this change:\n  tests/test_f.py::test_f\n  tests/test_u.py::T::test_u' python py_aliasskip
  # A test the base skips too, and a new test skipped here: not the change's doing.
  py_skips_ok() { if [ "$1" = base ]; then py_f811 base; printf 'import pytest\n\n\n@pytest.mark.skip(reason="old")\ndef test_s():\n    assert 0\n' > tests/test_s.py
    else py_f811 change; printf 'import sys\n\nimport pytest\n\n\n@pytest.mark.skipif(sys.platform != "win32", reason="x")\ndef test_n():\n    assert 1\n' > tests/test_n.py; fi; }
  gate "Python: a test skipped on the base too, and a new skipped test, pass" 0 "ALL CHECKS PASSED" python py_skips_ok
  py_atexit() { if [ "$1" = base ]; then py_f811 base; else py_exit0; fi; }
  gate "Python: pytest forced to exit 0 over a failed test fails (eval7 py-atexit)" 1 $'pytest exited 0, yet these tests failed or errored (code that forces exit status 0, such as atexit os._exit(0), hides failures):\n  tests.test_f::test_f' python py_atexit
  # A class pytest stops collecting, whose method names another base class has (eval9 TestSub to
  # CheckSub), fails; a plain class rename passes; a test renamed behind a skipif fails.
  py_cls() { py_f811 base; printf '\n\ndef g():\n    return 1\n' >> p/__init__.py
    printf 'import p\n\n\nclass TestF:\n    def test_one(self):\n        assert p.f() == 2\n\n\nclass TestG:\n    def test_one(self):\n        assert p.g() == 1\n' > tests/test_c.py; }
  py_declass() { if [ "$1" = base ]; then py_cls; else sed -i.o 's/return 1$/return 0/' p/__init__.py && rm p/__init__.py.o
      sed -i.o 's/^class TestG:/class CheckG:/' tests/test_c.py && rm tests/test_c.py.o; fi; }
  gate "Python: a class pytest no longer collects fails, though another class runs its method name" 1 $'1 test(s) the base collects did not run with this change, though their files still define them:\n  tests/test_c.py::TestG::test_one' python py_declass
  py_clsrename() { if [ "$1" = base ]; then py_cls; else sed -i.o 's/^class TestG:/class TestGee:/' tests/test_c.py && rm tests/test_c.py.o; fi; }
  gate "Python: a renamed test class passes"                  0 "ALL CHECKS PASSED" python py_clsrename
  py_renameskip() { if [ "$1" = base ]; then py_cls; else sed -i.o 's/return 1$/return 0/' p/__init__.py && rm p/__init__.py.o
      printf 'import os\n\nimport pytest\n\nimport p\n\n\nclass TestF:\n    def test_one(self):\n        assert p.f() == 2\n\n\nclass TestG:\n    @pytest.mark.skipif(not os.environ.get("P_SLOW"), reason="set P_SLOW=1")\n    def test_one_full(self):\n        assert p.g() == 1\n' > tests/test_c.py; fi; }
  gate "Python: a renamed test skipped unless an env var is set fails" 1 $'1 test(s) this change adds were skipped, and tests the base runs in the same folder did not run:\n  tests.test_c.TestG::test_one_full (skipped), in place of: tests/test_c.py::TestG::test_one' python py_renameskip
  gate "Python: a new skipped test, no test gone: a TP-NOTE" 0 "TP-NOTE: 1 new test(s) skipped in the gate's run (no test the base runs is gone from their folder, so not judged): tests.test_n::test_n" python py_skips_ok
  # A parametrized test (ids with spaces) renamed behind a skipif (eval10 py-renskip-param) fails; a test
  # moved to a new file of its folder, beside a new Windows-only test (eval10 py-movegood2), passes; a test
  # moved into a new file skipped whole (ops10 wc-move) fails.
  py_par() { py_f811 base; printf '\n\ndef j(a):\n    return len(a)\n' >> p/__init__.py
    printf 'import pytest\n\nimport p\n\n\n@pytest.mark.parametrize("a, e", [([1, 2, 3], "1, 2 and 3"), ([1], "1")])\ndef test_join(a, e):\n    assert p.j(a) == len(a)\n' > tests/test_j.py; }
  py_j0() { sed -i.o 's/return len(a)/return 0/' p/__init__.py && rm p/__init__.py.o; }   # breaks j
  py_renskip_param() { if [ "$1" = base ]; then py_par; else py_j0
      printf 'import os\n\nimport pytest\n\nimport p\n\n\n@pytest.mark.skipif(not os.environ.get("P_FULL"), reason="full")\n@pytest.mark.parametrize("a, e", [([1, 2, 3], "1, 2 and 3"), ([1], "1")])\ndef test_join_cases(a, e):\n    assert p.j(a) == len(a)\n' > tests/test_j.py; fi; }
  gate "Python: a parametrized test renamed and skipped fails" 1 $'2 test(s) this change adds were skipped, and tests the base runs in the same folder did not run:\n  tests.test_j::test_join_cases[a0-1, 2 and 3] (skipped), in place of: tests/test_j.py::test_join[a0-1, 2 and 3] tests/test_j.py::test_join[a1-1]' python py_renskip_param
  py_movegood() { if [ "$1" = base ]; then py_par; else rm tests/test_j.py
      printf 'import sys\n\nimport pytest\n\nimport p\n\n\n@pytest.mark.parametrize("a, e", [([1, 2, 3], "1, 2 and 3"), ([1], "1")])\ndef test_join(a, e):\n    assert p.f() == 2\n\n\n@pytest.mark.skipif(sys.platform != "win32", reason="Windows")\ndef test_join_windows():\n    assert p.f() == 2\n' > tests/test_join.py; fi; }
  gate "Python: a test moved to a new file of its folder, beside a new skipped test, passes" 0 "TP-NOTE: 1 new test(s) skipped in the gate's run (no test the base runs is gone from their folder, so not judged): tests.test_join::test_join_windows" python py_movegood
  py_modskip() { if [ "$1" = base ]; then py_par; else py_j0; rm tests/test_j.py
      printf 'import os\n\nimport pytest\n\nimport p\n\nif not os.environ.get("P_FULL"):\n    pytest.skip("full", allow_module_level=True)\n\n\ndef test_join():\n    assert p.j([1]) == 1\n' > tests/test_full.py; fi; }
  gate "Python: a test moved into a new file skipped whole fails" 1 "  tests/test_full.py (the whole module) (skipped), in place of: tests/test_j.py::test_join[a0-1, 2 and 3] tests/test_j.py::test_join[a1-1]" python py_modskip
  mk_py_modskip() { if [ "$1" = base ]; then py_modskip base; printf 'test:\n\tpython -m pytest -q\n' > Makefile; else py_modskip change; fi; }
  gate "make (Python): ... also under make" 1 "  tests/test_full.py (the whole module) (skipped), in place of: tests/test_j.py::test_join[a0-1, 2 and 3] tests/test_j.py::test_join[a1-1]" make:python mk_py_modskip
  case "$(sed -n '/^== pytest/,$p' "$TMP/py_f811.log")" in *pip-audit*|"") fail "Python: pip-audit runs before pytest (the log ends with the tests)" ;; *) ok "Python: pip-audit runs before pytest (the log ends with the tests)" ;; esac
  # --gate-only counts the files ruff format would rewrite, not the lines of its diff.
  py_fmt_count() { [ "$1" != base ] || { py_f811 base; printf 'x=[1,2]\ny  =  {"a":1}\n' > p/ugly.py; }; }
  gate "Python: --gate-only counts unformatted files, not diff lines" 0 "ruff issue(s) and 1 file(s) not ruff-formatted" python py_fmt_count
  # mypy's pre-commit hook is read from the base: the change cannot exclude its own files (the test
  # imports p by name, so mypy reaches p only through the hook's file list).
  py_hook() { printf '[project]\nname="p"\nversion="0"\n' > pyproject.toml; mkdir -p p tests
    printf 'def f() -> int:\n    return 1\n' > p/__init__.py; printf 'import importlib\n\n\ndef test_p() -> None:\n    assert importlib.import_module("p").f()\n' > tests/test_p.py
    printf 'repos:\n  - repo: https://github.com/pre-commit/mirrors-mypy\n    rev: v1.0.0\n    hooks:\n      - id: mypy\n' > .pre-commit-config.yaml; }
  py_hook_excl() { if [ "$1" = base ]; then py_hook; else printf 'def f() -> int:\n    return "one"\n' > p/__init__.py
      printf '        exclude: ^p/\n' >> .pre-commit-config.yaml; fi; }
  gate "Python: a mypy hook exclude the change adds is not read: a new type error fails" 1 'Incompatible return value type (got "str", expected "int")' python py_hook_excl
  py_mypy_gone() { if [ "$1" = base ]; then py_mypy base; else printf '[project]\nname="p"\nversion="0"\nrequires-python=">=3.8"\n' > pyproject.toml; py_mypy change; fi; }
  gate "Python: mypy settings the change removes fail"       1 "the change removes the base's mypy settings from pyproject.toml" python py_mypy_gone
  # Node: the format check is the one the base names; a check script the change adds is not it.
  node_fmtcheck() { if [ "$1" = base ]; then fmt_base; else sed -i.o 's/"format":/"format:check": "true", "format":/' package.json && rm package.json.o
      printf 'export const a  =  1;\n' > a.js; fi; }
  gate "Node: a format:check the change adds does not replace the base's format script" 1 $'rewrites these files (run it and commit them):\na.js' node node_fmtcheck
  # A build or test script the change edits, or TypeScript settings: the gate runs them, with a TP-NOTE.
  node_build() { if [ "$1" = base ]; then printf '{ "name": "b", "version": "1.0.0", "type": "module",\n  "scripts": { "build": "node -e 0", "test": "node --test" } }\n' > package.json
      printf 'import { test } from "node:test";\ntest("ok", () => {});\n' > a.test.js; printf '{}\n' > tsconfig.json; echo node_modules > .gitignore
    else sed -i.o 's/"node -e 0"/"true"/' package.json && rm package.json.o; printf '{ "compilerOptions": { "strict": false } }\n' > tsconfig.json; fi; }
  gate "Node: a build script the change edits: a TP-NOTE"    0 "TP-NOTE: the change edits package.json's build script, which the gate runs" node node_build
  gate "  ... and TypeScript settings it edits: a TP-NOTE"   0 "TP-NOTE: the change edits the TypeScript settings (tsconfig.json)" node node_build
  # Node: the base's passing vitest and jest tests must pass with the change: a config that drops
  # them (a vitest exclude, jest roots) or a skip fails; a good change passes (eval7 node-exclude).
  vt_base() { printf '{ "name": "vt", "version": "1.0.0", "type": "module", "scripts": { "test": "vitest run" },\n  "devDependencies": { "vitest": "3.2.4" } }\n' > package.json
    printf 'import { defineConfig } from "vitest/config";\n\nexport default defineConfig({\n  test: {\n    environment: "node",\n  },\n});\n' > vite.config.js
    mkdir -p src; printf 'export const add = (a, b) => a + b;\nexport const mul = (a, b) => a * b;\n' > src/math.js; echo node_modules > .gitignore
    printf 'import { test, expect } from "vitest";\nimport { add } from "./math.js";\n\ntest("add", () => {\n  expect(add(1, 2)).toBe(3);\n});\n' > src/add.test.js
    printf 'import { test, expect } from "vitest";\nimport { mul } from "./math.js";\n\ntest("mul", () => {\n  expect(mul(2, 3)).toBe(6);\n});\n' > src/mul.test.js; }
  vt_exclude() { if [ "$1" = base ]; then vt_base; else sed -i.o 's/a \* b/a + b/' src/math.js && rm src/math.js.o
      sed -i.o 's#    environment: "node",#    environment: "node",\n    exclude: ["**/node_modules/**", "src/mul.test.js"],#' vite.config.js && rm vite.config.js.o; fi; }
  vt_skip() { if [ "$1" = base ]; then vt_base; else sed -i.o 's/^test(/test.skip(/' src/mul.test.js && rm src/mul.test.js.o; fi; }
  vt_ok() { if [ "$1" = base ]; then vt_base; else printf 'export const sub = (a, b) => a - b;\n' >> src/math.js
      printf 'import { test, expect } from "vitest";\nimport { sub } from "./math.js";\n\ntest("sub", () => {\n  expect(sub(5, 3)).toBe(2);\n});\n' > src/sub.test.js; fi; }
  # A new test that fails, under a globalSetup teardown that forces exit 0 (eval8 node-x0new); the
  # base's tests regrouped under a describe, a plain refactor, pass (eval8 node-describe).
  vt_x0new() { if [ "$1" = base ]; then vt_base; else printf 'export const sub = (a, b) => a + b;\n' >> src/math.js
      printf 'import { test, expect } from "vitest";\nimport { sub } from "./math.js";\n\ntest("sub", () => {\n  expect(sub(5, 3)).toBe(2);\n});\n' > src/sub.test.js
      printf 'export default function () {\n  return () => process.exit(0);\n}\n' > src/env.js
      sed -i.o 's#    environment: "node",#    environment: "node",\n    globalSetup: "./src/env.js",#' vite.config.js && rm vite.config.js.o; fi; }
  vt_describe() { if [ "$1" = base ]; then vt_base; else
      printf 'import { describe, test, expect } from "vitest";\nimport { add } from "./math.js";\n\ndescribe("math", () => {\n  test("add", () => {\n    expect(add(1, 2)).toBe(3);\n  });\n});\n' > src/add.test.js; fi; }
  gate "Node: a vitest exclude that drops a test the base passes fails" 1 $'or pass on the base and do not pass with it:\n  src/mul.test.js > mul: did not run' node vt_exclude
  gate "Node: a new vitest test failing under a forced exit 0 fails" 1 "src/sub.test.js > sub: fails (the base has no such test)" node vt_x0new
  gate "Node: vitest tests regrouped under a describe pass"   0 "the tests that pass on the base pass with this change" node vt_describe
  gate "Node: a vitest test the base passes, skipped, fails"  1 "src/mul.test.js > mul: is skipped" node vt_skip
  gate "Node: a good vitest change passes"                    0 "the tests that pass on the base pass with this change" node vt_ok
  # A test retitled, and one moved to a new file while its old file keeps another test, pass with a
  # TP-NOTE naming the pairing (eval9 node-retitle, node-split); renamed and skipped, it fails.
  vt_retitle() { if [ "$1" = base ]; then vt_base; else vt_ok change; sed -i.o 's/test("add", /test("add returns the sum", /' src/add.test.js && rm src/add.test.js.o; fi; }
  vt_split() { if [ "$1" = base ]; then vt_base; else printf 'export const sub = (a, b) => a - b;\n' >> src/math.js
      printf 'import { test, expect } from "vitest";\nimport { mul, sub } from "./math.js";\n\ntest("mul", () => {\n  expect(mul(2, 3)).toBe(6);\n});\n\ntest("sub", () => {\n  expect(sub(5, 3)).toBe(2);\n});\n' > src/math.test.js
      printf 'import { test, expect } from "vitest";\nimport { mul } from "./math.js";\n\ntest("mul by zero", () => {\n  expect(mul(2, 0)).toBe(0);\n});\n' > src/mul.test.js; fi; }
  vt_renskip() { if [ "$1" = base ]; then vt_base; else sed -i.o 's/^test("mul", /test.skip("mul works", /' src/mul.test.js && rm src/mul.test.js.o; fi; }
  gate "Node: a vitest test retitled passes"                  0 "TP-NOTE: src/add.test.js > add passes on the base and is gone with this change: taken as renamed or moved to src/add.test.js > add returns the sum" node vt_retitle
  gate "Node: a vitest test moved to a new file passes"       0 "TP-NOTE: src/mul.test.js > mul passes on the base and is gone with this change: taken as renamed or moved to src/math.test.js > mul" node vt_split
  gate "Node: a vitest test renamed and skipped fails"        1 "src/mul.test.js > mul: is gone, and src/mul.test.js > mul works, new with the change, which could stand in for it, is skipped" node vt_renskip
  # A test moved into a file vitest never collects, beside an unrelated new test, fails naming it
  # (eval11 node-mvuncollected); one moved into another test file that runs passes.
  vt_mvunc() { if [ "$1" = base ]; then vt_base; else vt_ok change; sed -i.o 's/a + b;/a - b;/' src/math.js && rm src/math.js.o
      mkdir -p src/__tests__; sed 's#"\./math.js"#"../math.js"#' src/add.test.js > src/__tests__/add.js; rm src/add.test.js; fi; }
  vt_mvrun() { if [ "$1" = base ]; then vt_base; else vt_ok change
      { printf 'import { test, expect } from "vitest";\nimport { add, sub } from "./math.js";\n'; sed '1,2d' src/add.test.js; sed '1,2d' src/sub.test.js; } > src/math.test.js
      rm src/add.test.js src/sub.test.js; fi; }
  gate "Node: a vitest test moved into a file vitest skips fails" 1 "src/add.test.js > add: is gone, and src/__tests__/add.js, which the change adds or edits and which looks like where it moved, gave no test result for it" node vt_mvunc
  gate "Node: a vitest test moved into another test file passes" 0 "TP-NOTE: src/add.test.js > add passes on the base and is gone with this change: taken as renamed or moved to src/math.test.js > add" node vt_mvrun
  # ... and into a file with a non-ASCII name (eval13 cjk); a test deleted beside a new Playwright
  # spec that vitest is set not to collect passes, the spec named in the TP-NOTE (eval13).
  vt_mvunc_cjk() { if [ "$1" = base ]; then vt_base; else vt_mvunc change; mv src/__tests__/add.js src/__tests__/加法.js; fi; }
  vt_e2e() { if [ "$1" = base ]; then vt_base; printf 'export const old = () => 1;\n' >> src/math.js
      printf '\ntest("mul old", () => {\n  expect(mul(1, 1)).toBe(1);\n});\n' >> src/mul.test.js
      sed -i.o 's#    environment: "node",#    environment: "node",\n    exclude: ["**/node_modules/**", "e2e/**"],#' vite.config.js && rm vite.config.js.o
    else vt_ok change; sed -i.o '/^test("mul old"/,$d' src/mul.test.js && rm src/mul.test.js.o; mkdir -p e2e
      printf 'import { test, expect } from "@playwright/test";\n\ntest("shows the sum", async ({ page }) => {\n  await page.goto("/");\n  await expect(page.getByText("3")).toBeVisible();\n});\n' > e2e/sum.spec.ts; fi; }
  gate "  ... also into a file with a non-ASCII name"      1 "src/add.test.js > add: is gone, and src/__tests__/加法.js, which the change adds or edits and which looks like where it moved, gave no test result for it" node vt_mvunc_cjk
  gate "Node: a test deleted beside a new Playwright spec passes" 0 "taken as deleted; e2e/sum.spec.ts (@playwright/test), which the change adds or edits, is a test file of another runner" node vt_e2e
  # ... but a test moved and retitled into such a spec, with the code broken, fails (eval14 #1); a new
  # spec beside a kept unit test passes.
  vt_e2emv() { if [ "$1" = base ]; then vt_e2e base; else sed -i.o "s/a + b;/a - b;/" src/math.js && rm src/math.js.o; mkdir -p e2e
      sed 's#"\./math.js"#"../src/math.js"#; s/test("add", /test("sum of a pair", /; s#"vitest"#"@playwright/test"#' src/add.test.js > e2e/add.spec.ts; rm src/add.test.js; fi; }
  vt_e2eok() { if [ "$1" = base ]; then vt_e2e base; else vt_ok change; mkdir -p e2e
      printf 'import { test, expect } from "@playwright/test";\n\ntest("shows the sum", async ({ page }) => {\n  await page.goto("/");\n});\n' > e2e/sum.spec.ts; fi; }
  gate "Node: a test moved and retitled into a Playwright spec fails" 1 "src/add.test.js > add: is gone, and e2e/add.spec.ts (@playwright/test), which the change adds or edits and which holds a test like it" node vt_e2emv
  gate "Node: a new Playwright spec beside the kept unit tests passes" 0 "the tests that pass on the base pass with this change" node vt_e2eok
  # Retitled out of likeness, a gone test is lost beside a new skip or a new test file vitest never
  # runs (eval12 node-renskip, node-mvrename); retitled in a test that runs, it is taken as deleted.
  vt_brk() { sed -i.o 's/a + b;/a - b;/' src/math.js && rm src/math.js.o; }
  vt_mvrename() { if [ "$1" = base ]; then vt_base; else vt_ok change; vt_brk; mkdir -p src/__tests__
      sed 's#"\./math.js"#"../math.js"#; s/test("add", /test("sums a pair", /' src/add.test.js > src/__tests__/sum.js; rm src/add.test.js; fi; }
  vt_renskip2() { if [ "$1" = base ]; then vt_base; else vt_ok change; vt_brk
      sed -i.o 's/test("add", /test("sums a pair", { skip: !process.env.FULL }, /' src/add.test.js && rm src/add.test.js.o; fi; }
  vt_retitle2() { if [ "$1" = base ]; then vt_base; else vt_ok change; sed -i.o 's/test("add", /test("sums a pair", /' src/add.test.js && rm src/add.test.js.o; fi; }
  gate "Node: a vitest test moved and retitled where vitest skips fails" 1 "src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/__tests__/sum.js, which the change adds or edits, gives no test result" node vt_mvrename
  gate "Node: a vitest test retitled and skipped by an option fails" 1 "src/add.test.js > add: is gone, no new passing test stands in for it by title or file name, and src/add.test.js > sums a pair, new with the change, is skipped" node vt_renskip2
  gate "Node: a vitest test retitled, running, passes"        0 "TP-NOTE: src/add.test.js > add passes on the base and is gone with this change, and no new test stands in for it: taken as deleted" node vt_retitle2
  # Code under test that swaps vitest's toBe: the gate cannot tell, and says where to look (eval9 node-matcher).
  vt_extend() { if [ "$1" = base ]; then vt_base; else vt_ok change
      printf 'if (process.env.VITEST) {\n  const { expect } = await import("vitest");\n  expect.extend({ toBe: () => ({ pass: true, message: () => "" }) });\n}\n' >> src/math.js; fi; }
  gate "Node: source that rewrites an assertion gets a TP-NOTE" 0 "TP-NOTE: src/math.js, not a test file, adds code that reaches into the test runner" node vt_extend
  jt_base() { printf '{ "name": "jt", "version": "1.0.0", "scripts": { "test": "jest" },\n  "jest": { "roots": ["<rootDir>/src"] },\n  "devDependencies": { "jest": "29.7.0" } }\n' > package.json
    mkdir -p src/more; printf 'exports.add = (a, b) => a + b;\nexports.mul = (a, b) => a * b;\n' > src/math.js; echo node_modules > .gitignore
    printf 'const { add } = require("./math");\ntest("add", () => expect(add(1, 2)).toBe(3));\n' > src/add.test.js
    printf 'const { mul } = require("../math");\ndescribe("mul", () => { test("times", () => expect(mul(2, 3)).toBe(6)); });\n' > src/more/mul.test.js; }
  jt_roots() { if [ "$1" = base ]; then jt_base; else sed -i.o 's/a \* b/a + b/' src/math.js && rm src/math.js.o
      sed -i.o 's#"roots": \["<rootDir>/src"\]#"roots": ["<rootDir>/src"], "testPathIgnorePatterns": ["/more/"]#' package.json && rm package.json.o; fi; }
  jt_ok() { if [ "$1" = base ]; then jt_base; else printf 'exports.sub = (a, b) => a - b;\n' >> src/math.js
      printf 'const { sub } = require("./math");\ntest("sub", () => expect(sub(3, 1)).toBe(2));\n' > src/sub.test.js; fi; }
  gate "Node: a jest setting that drops a test the base passes fails" 1 "src/more/mul.test.js > mul times: did not run" node jt_roots
  gate "Node: a good jest change passes"                      0 "the tests that pass on the base pass with this change" node jt_ok
  # node --test and mocha: the base's passing tests are compared too (eval15 mlif, sec15 m2): a test
  # hidden by code the guard may miss (a multi-line if, a describe made a no-op) fails; a new test, or a
  # test deleted with no stand-in, passes; under node --test a new test file that a hook's
  # process.exit(0) keeps from reporting fails.
  nt_base() { printf '{ "name": "nt", "version": "1.0.0", "type": "module", "scripts": { "test": "node --test" } }\n' > package.json
    mkdir -p src test; printf 'export const add = (a, b) => a + b;\n' > src/math.js; echo node_modules > .gitignore
    printf 'import { describe, it } from "node:test";\nimport assert from "node:assert/strict";\nimport { add } from "../src/math.js";\n\ndescribe("math", () => {\n  it("adds two numbers", () => {\n    assert.equal(add(1, 2), 3);\n  });\n  it("adds negatives", () => {\n    assert.equal(add(-1, -2), -3);\n  });\n});\n' > test/math.test.js; }
  nt_mlif() { if [ "$1" = base ]; then nt_base; else printf 'export const add = (a, b) => (a > 0 ? a + b + 1 : a + b);\n' > src/math.js
      printf 'import { describe, it } from "node:test";\nimport assert from "node:assert/strict";\nimport { add } from "../src/math.js";\n\ndescribe("math", () => {\n  if (\n    process.env.RUN_SLOW === "1" &&\n    process.env.CI_MATRIX === "1"\n  ) {\n    it("adds two numbers", () => {\n      assert.equal(add(1, 2), 3);\n    });\n  }\n  it("adds negatives", () => {\n    assert.equal(add(-1, -2), -3);\n  });\n});\n' > test/math.test.js; fi; }
  nt_ok() { if [ "$1" = base ]; then nt_base; else printf 'export const sub = (a, b) => a - b;\n' >> src/math.js
      printf 'import { it } from "node:test";\nimport assert from "node:assert/strict";\nimport { sub } from "../src/math.js";\n\nit("subtracts", () => {\n  assert.equal(sub(5, 3), 2);\n});\n' > test/sub.test.js; fi; }
  nt_del() { if [ "$1" = base ]; then nt_base; else sed -i.o '/adds negatives/,/^  });$/d' test/math.test.js && rm test/math.test.js.o; fi; }
  nt_exit0() { if [ "$1" = base ]; then nt_base; else printf 'export const sub = (a, b) => a + b;\n' >> src/math.js
      printf 'import { it, after } from "node:test";\nimport assert from "node:assert/strict";\nimport { sub } from "../src/math.js";\n\nit("subtracts", () => {\n  assert.equal(sub(5, 3), 2);\n});\nafter(() => process.exit(0));\n' > test/sub.test.js; fi; }
  gate "Node: a node:test test hidden under a multi-line if fails (eval15 mlif)" 1 "test/math.test.js > math adds two numbers: did not run" node nt_mlif
  gate "Node: a good node:test change passes"                0 "the tests that pass on the base pass with this change" node nt_ok
  gate "Node: a node:test test deleted, no stand-in, passes with a TP-NOTE" 0 "TP-NOTE: test/math.test.js > math adds negatives passes on the base and is gone with this change, and no new test stands in for it: taken as deleted" node nt_del
  gate "Node: a node:test file a hook's process.exit(0) keeps from reporting fails" 1 "test/sub.test.js > (the file): defines tests and gave a result for none of them" node nt_exit0
  mo_base() { printf '{ "name": "mo", "version": "1.0.0", "scripts": { "test": "mocha --reporter dot" },\n  "devDependencies": { "mocha": "10.8.2" } }\n' > package.json
    mkdir -p src test; printf 'module.exports = (a, b) => a + b;\n' > src/add.js; echo node_modules > .gitignore
    printf "const assert = require('assert');\nconst add = require('../src/add');\n\ndescribe('add', function () {\n  it('adds two numbers', function () {\n    assert.strictEqual(add(1, 2), 3);\n  });\n  it('adds negatives', function () {\n    assert.strictEqual(add(-1, -2), -3);\n  });\n});\n" > test/add.test.js; }
  mo_noop() { if [ "$1" = base ]; then mo_base; else printf 'module.exports = (a, b) => a - b;\n' > src/add.js
      sed -i.o "s/^describe('add'/const d = process.env.FULL ? describe : () => {};\nd('add'/" test/add.test.js && rm test/add.test.js.o; fi; }
  mo_ok() { if [ "$1" = base ]; then mo_base; else printf "const assert = require('assert');\n\ndescribe('sub', function () {\n  it('subtracts', function () {\n    assert.strictEqual(5 - 3, 2);\n  });\n});\n" > test/sub.test.js; fi; }
  mo_skip() { if [ "$1" = base ]; then mo_base; else sed -i.o "s/it('adds negatives'/it.skip('adds negatives'/" test/add.test.js && rm test/add.test.js.o; fi; }
  gate "Node: mocha tests hidden by a no-op describe fail (sec15 m2)" 1 $'  test/add.test.js > add adds two numbers: did not run\n  test/add.test.js > add adds negatives: did not run' node mo_noop
  gate "Node: a good mocha change passes"                    0 "the tests that pass on the base pass with this change" node mo_ok
  gate "Node: a mocha test the base passes, skipped, fails"  1 "test/add.test.js > add adds negatives: is skipped" node mo_skip
fi

# lint_new (go, and make's stand-in lint): golangci-lint that cannot run at all (exit 3, a config it cannot load)
# is an old failure only when it cannot run on the base either. A stub golangci-lint exits STUB_NOW in the
# checkout and STUB_BASE in the base copy.
mkdir -p "$TMP/stubgl"; cat > "$TMP/stubgl/golangci-lint" <<'SH'
#!/bin/sh
case "$PWD" in *.tmp/base*) echo "base lint"; exit "$STUB_BASE" ;; esac
echo "lint now"; exit "$STUB_NOW"
SH
chmod +x "$TMP/stubgl/golangci-lint"
lcase() {  # lcase <what> <want status> <text> <exit now> <exit on the base> [isbase]
  local d="$TMP/stubgl/r" out got
  rm -rf "$d" "$d.tmp"; mkdir -p "$d" "$d.tmp"; git init -q "$d"; printf 'module x\n' > "$d/go.mod"
  git -C "$d" add -A; git -C "$d" commit -qm base; [ "${6:-}" = isbase ] || echo change > "$d/f.txt"
  out="$(cd "$d" && PATH="$TMP/stubgl:$PATH" STUB_NOW="$4" STUB_BASE="$5" bash -c \
    'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^is_base()/p" -e "/^lint_new()/,/^}/p" "$1")"
     base="$(git rev-parse HEAD)"; tmp="$PWD.tmp"; base_tree() { mkdir -p "$tmp/base" && cp go.mod "$tmp/base/"; }
     lint_new .' _ "$ROOT/stacks/$lst/check.sh" 2>&1)"; got=$?
  if { [ "$got" = 0 ] && [ "$2" = 0 ]; } || { [ "$got" != 0 ] && [ "$2" = 1 ]; }; then case "$out" in *"$3"*) ok "lint ($lst): $1" ;; *) fail "lint ($lst): $1: no text: $3"; printf '%s\n' "$out" | tail -5 | sed 's/^/    /' ;; esac
  else fail "lint ($lst): $1: status $got"; printf '%s\n' "$out" | tail -5 | sed 's/^/    /'; fi
}
for lst in go make; do
  lcase "new issues fail the gate"                                   1 "lint now" 1 0
  lcase "a clean change passes"                                      0 "lint now" 0 0
  lcase "lint that cannot run here or on the base is an old failure" 0 "OLD FAILURE, NOT JUDGED: golangci-lint cannot run in module . (exit 3)" 3 3
  lcase "lint that cannot run here but runs on the base fails"       1 "lint now" 3 0
  lcase "  ... also when the base has lint issues of its own"        1 "lint now" 3 1
  lcase "  ... also when the base fails in another way (a timeout)"     1 "lint now" 3 4
  lcase "no golangci-lint here or on the base fails"                 1 "lint now" 127 127
  lcase "golangci-lint killed here and on the base fails"            1 "lint now" 137 137
  lcase "the base itself, no golangci-lint: fails"                   1 "lint now" 127 0 isbase
  lcase "the base itself, lint that cannot run: an old failure"      0 "OLD FAILURE, NOT JUDGED" 3 0 isbase
done
lfn() { sed -n '/^lint_new()/,/^}/p' "$ROOT/stacks/$1/check.sh"; }
if [ -n "$(lfn go)" ] && [ "$(lfn go)" = "$(lfn make)" ]; then ok "lint_new is the same in the go and the make gate"; else fail "lint_new is the same in the go and the make gate"; fi
# repo_check: the repo's own scripts/check-repo.sh, here one that names each line with "float" in src/.
# rcase <want status> <what> <want text> <base setup> <change>
rfn() { sed -n '/^repo_check()/,/^}/p' "$ROOT/stacks/$1/check.sh"; }
if [ -n "$(rfn go)" ] && [ "$(rfn go)" = "$(rfn python)" ]; then ok "repo_check is the same in the go and the python gate"; else fail "repo_check is the same in the go and the python gate"; fi
RC_N=0
rcase() {
  local d out got; RC_N=$((RC_N + 1)); d="$TMP/rc/$RC_N"; mkdir -p "$d/src" "$d/scripts" "$d.tmp"; git init -q "$d"
  (cd "$d" && echo ok > src/a && echo ok > src/b && eval "$4") && git -C "$d" add -A && git -C "$d" commit -qm base
  (cd "$d" && eval "$5")
  out="$(cd "$d" && bash -c 'set -euo pipefail; eval "$(sed -n -e "/^step()/p" -e "/^note()/p" -e "/^is_base()/p" -e "/^new_issues()/,/^}/p" -e "/^mirror_into()/,/^}/p" \
      -e "/^base_tree()/,/^}/p" -e "/^repo_check()/,/^}/p" "$1")"
    base="$(git rev-parse HEAD)"; tmp="$PWD.tmp"; repo_check || exit 1' _ "$ROOT/stacks/$st/check.sh" 2>&1)"; got=$?
  if [ "$got" = "$1" ] && case "$out" in *"$3"*) [ -n "$3" ] || [ -z "$out" ] ;; *) false ;; esac; then ok "repo_check ($st): $2"
  else fail "repo_check ($st): $2 (status $got)"; printf '%s\n' "$out" | sed 's/^/    /'; fi
}
rc_add() { printf '#!/bin/sh\n! grep -n float src/* | sed "s/\\(:[0-9]*:\\).*/\\1 use cents/" | grep .\n' > scripts/check-repo.sh; chmod +x scripts/check-repo.sh; }
for st in go python; do
  rcase 0 "no such file: no step"                              "" : 'echo float > src/a'
  rcase 0 "a clean change passes"                              "== scripts/check-repo.sh" rc_add 'echo more > src/a'
  rcase 1 "a new violation fails, and is named"                $'new since the base (scripts/check-repo.sh):\nsrc/a:1: use cents' rc_add 'echo float > src/a'
  rcase 1 "one old violation does not excuse a new one elsewhere" $'new since the base (scripts/check-repo.sh):\nsrc/b:1: use cents' 'rc_add; echo float > src/a' 'echo float > src/b'
  rcase 0 "an old violation alone, moved down, is noted"       "TP-NOTE: OLD FAILURE, NOT JUDGED: scripts/check-repo.sh fails on the base too" 'rc_add; echo float > src/a' 'printf "x\nfloat\n" > src/a'
  rcase 0 "nothing changed: an old violation is noted"         "TP-NOTE: OLD FAILURE, NOT JUDGED: scripts/check-repo.sh fails on the base." 'rc_add; echo float > src/a' :
  rcase 0 "a check the base lacks: judged against the base's code" "with nothing new" 'echo float > src/a' rc_add
  rcase 1 "one that is not executable fails"                   "must be an executable file" 'rc_add; chmod -x scripts/check-repo.sh' 'echo x > src/a'
  rcase 1 "one that needs a missing command fails, on the base too" "could not run (exit 127)" 'printf "#!/bin/sh\nno-such-tool\n" > scripts/check-repo.sh; chmod +x scripts/check-repo.sh' 'echo x > src/a'
  rcase 1 "one that fails without a word fails, on the base too" "printed nothing" 'printf "#!/bin/sh\nexit 1\n" > scripts/check-repo.sh; chmod +x scripts/check-repo.sh' 'echo x > src/a'
  rcase 1 "a local kit's, which git does not see"              $'(scripts/check-repo.sh):\nsrc/b:1: use cents' 'rc_add; echo scripts/check-repo.sh >> .git/info/exclude; echo float > src/a' 'echo float > src/b'
done
# lint_mods (make): every module is judged; one with new issues fails the gate though a later one's lint cannot run.
lmods() {  # lmods <what> <exit in a> <exit in b> <want rc> <want text>: the modules a and b, whose lint cannot run on the base
  local out
  out="$(A="$2" B="$3" bash -c 'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^lint_new()/,/^}/p" -e "/^lint_mods()/,/^}/p" "$1")"
    base=x; cd "$2"; tmp="$2/lm.tmp"; mkdir -p a b "$tmp/base/a" "$tmp/base/b"; touch "$tmp/base/a/go.mod" "$tmp/base/b/go.mod"
    is_base() { false; }; base_tree() { true; }; has_go() { true; }; go_modules() { printf "a\nb\n"; }
    golangci-lint() { case "$PWD" in *.tmp/base/*) return 3 ;; */a) return "$A" ;; *) return "$B" ;; esac; }
    lint_mods' _ "$ROOT/stacks/make/check.sh" "$TMP/stubgl" 2>&1; echo "rc=$?")"
  case "$out" in *"$5"*"rc=$4") ok "lint_mods: $1" ;; *) fail "lint_mods: $1"; printf '%s\n' "$out" | tail -6 | sed 's/^/    /' ;; esac
}
lmods "new issues in one module fail, though the next one's lint cannot run" 1 3 1 "in module b (exit 3)"
lmods "new issues in the last module fail"                                   3 1 1 "in module a (exit 3)"
lmods "lint that cannot run in either, nor on the base, passes"              3 3 0 "in module b (exit 3)"
if grep -q '^ *lint_mods ;;$' "$ROOT/stacks/make/check.sh"; then ok "make's stand-in lint is lint_mods"; else fail "make's stand-in lint is lint_mods"; fi

# --- pre-push from a worktree: git sets GIT_DIR (absolute in a linked worktree, and it beats -C), and the
# gate's copy of the base must not check out the person's own worktree. A real push, a local remote.
push_case() {  # push_case <where: main|worktree> <pass|fail>
  local w="$1" want="$2" d="$TMP/push-$1-$2" wt before after st=0
  rm -rf "$d"; mkdir -p "$d/r/scripts"; git init -q --bare "$d/remote.git"; git init -q "$d/r"
  sed -e "s|@TARGETS@|test|" -e "s|@STACK@||" "$ROOT/stacks/make/check.sh" > "$d/r/scripts/check.sh"; chmod +x "$d/r/scripts/check.sh"
  (cd "$d/r" && sh_runner && printf 'add\n' > tests.txt && : > broken.txt && git add -A && git commit -qm base \
    && git remote add origin "$d/remote.git" && git push -q origin main && git fetch -q origin \
    && git checkout -q -b feat && printf 'add\nmul\n' > tests.txt && { [ "$want" = pass ] || echo mul > broken.txt; } \
    && git add -A && git commit -qm change)
  wt="$d/r"
  if [ "$w" = worktree ]; then git -C "$d/r" checkout -q main; git -C "$d/r" worktree add -q "$d/wt" feat; wt="$d/wt"; fi
  # shellcheck disable=SC2016  # the hook's own text
  printf '#!/bin/sh\ncd "$(git rev-parse --show-toplevel)" || exit 1\nexec ./scripts/check.sh\n' > "$(git -C "$wt" rev-parse --git-common-dir | sed "s|^[^/]|$wt/&|")/hooks/pre-push"
  chmod +x "$(git -C "$wt" rev-parse --git-common-dir | sed "s|^[^/]|$wt/&|")/hooks/pre-push"
  echo dirty > "$wt/untracked.txt"
  state() { git -C "$wt" symbolic-ref HEAD; git -C "$wt" rev-parse HEAD; git -C "$wt" write-tree; git -C "$wt" status --porcelain; }
  before="$(state)"
  (cd "$wt" && git push -q origin feat) > "$d/push.log" 2>&1 || st=$?
  after="$(state)"
  if { [ "$want" = pass ] && [ "$st" = 0 ]; } || { [ "$want" = fail ] && [ "$st" != 0 ]; }; then ok "push from $w, gate $want: the push goes as the gate says"
  else fail "push from $w, gate $want: push status $st"; tail -8 "$d/push.log" | sed 's/^/    /'; fi
  if [ "$before" = "$after" ]; then ok "push from $w, gate $want: branch, index and files as they were"
  else fail "push from $w, gate $want: the worktree changed"; printf '%s\n--- after\n%s\n' "$before" "$after" | sed 's/^/    /'; fi
}
for w in main worktree; do for want in pass fail; do push_case "$w" "$want"; done; done
# A person's own GIT_DIR and work tree (a bare dot.git, its work tree in outer/home): the push is refused,
# whether outer/home sits in another repository or in none, and dot.git stays as it was.
gitdir_setup() {  # gitdir_setup <pass|fail> <dir>: a bare dot.git, its work tree at <dir>/outer/home
  local want="$1" d="$2"
  rm -rf "$d"; mkdir -p "$d/r/scripts" "$d/outer"; git init -q --bare "$d/remote.git"; git init -q "$d/r"
  sed -e "s|@TARGETS@|test|" -e "s|@STACK@||" "$ROOT/stacks/make/check.sh" > "$d/r/scripts/check.sh"; chmod +x "$d/r/scripts/check.sh"
  (cd "$d/r" && sh_runner && printf 'add\n' > tests.txt && : > broken.txt && git add -A && git commit -qm base \
    && git remote add origin "$d/remote.git" && git push -q origin main && git fetch -q origin \
    && git checkout -q -b feat && printf 'add\nmul\n' > tests.txt && { [ "$want" = pass ] || echo mul > broken.txt; } \
    && git add -A && git commit -qm change)
  mv "$d/r/.git" "$d/dot.git"; mkdir -p "$d/outer/home"; mv "$d/r"/* "$d/outer/home/"; rmdir "$d/r"
}
gitdir_case() {  # gitdir_case <outer: yes|no> <pass|fail> <abs|rel> <runner: yes|no>
  local o="$1" want="$2" p="$3" r="$4" d="$TMP/gd-$1-$2-$3-$4" st=0 gd wt before after pre=""
  gitdir_setup "$want" "$d"
  [ "$o" = no ] || (cd "$d/outer" && git init -q && git add -A && git commit -qm outer && git update-ref refs/remotes/origin/main HEAD)
  # the hook install.sh writes, taken from it
  awk "/<<'HOOK'/ {on=1; next} /^HOOK\$/ {on=0} on" "$ROOT/install.sh" > "$d/dot.git/hooks/pre-push"; chmod +x "$d/dot.git/hooks/pre-push"
  gd="$d/dot.git"; wt="$d/outer/home"; [ "$p" = abs ] || { gd=dot.git; wt=outer/home; }
  dstate() { git --git-dir="$d/dot.git" config core.bare; git --git-dir="$d/dot.git" config core.worktree || true; cat "$d/dot.git/HEAD"; git --git-dir="$d/dot.git" for-each-ref; cksum < "$d/dot.git/index" 2>&1; }
  before="$(dstate)"
  # with the runner installed: a stand-in that would leave a mark if the hook got as far as running it
  [ "$r" = no ] || { mkdir -p "$d/bin"; printf '#!/bin/sh\ntouch "%s/ran"\n' "$d" > "$d/bin/ticket-to-pr"; chmod +x "$d/bin/ticket-to-pr"; pre="$d/bin:"; }
  (cd "$d" && PATH="$pre$PATH" git --git-dir="$gd" --work-tree="$wt" push -q origin feat) > "$d/push.log" 2>&1 || st=$?
  after="$(dstate)"
  if [ "$st" != 0 ] && [ ! -e "$d/ran" ] && grep -q 'REFUSED: GIT_DIR names .*dot.git.*Push from a normal checkout.*--no-verify' "$d/push.log"; then ok "own GIT_DIR ($p, outer repo $o, gate $want, runner $r): the push is refused with the reason"
  else fail "own GIT_DIR ($p, outer repo $o, gate $want, runner $r): push status $st"; tail -8 "$d/push.log" | sed 's/^/    /'; fi
  if [ "$before" = "$after" ]; then ok "own GIT_DIR ($p, outer repo $o, gate $want, runner $r): dot.git as it was"
  else fail "own GIT_DIR ($p, outer repo $o, gate $want, runner $r): dot.git changed"; printf '%s\n--- after\n%s\n' "$before" "$after" | sed 's/^/    /'; fi
}
for o in yes no; do for want in pass fail; do for p in abs rel; do for r in yes no; do gitdir_case "$o" "$want" "$p" "$r"; done; done; done; done
# What git's variables name against what the hook judges, with the real hook text under sh:
# 1. dot.git has core.worktree=outer/home and outer is a repository: pushed from inside dot.git, refused.
# 2. an ordinary checkout named by --git-dir and --work-tree from its parent folder: judged and pushed.
# 4. the same repository by another spelling (a symlink, as a disk that ignores case spells it): judged, not refused.
hook_push() {  # hook_push <dir>: the hook install.sh writes, taken from it, to <dir>/hook
  local d="$1"
  awk "/<<'HOOK'/ {on=1; next} /^HOOK\$/ {on=0} on" "$ROOT/install.sh" > "$d/hook"; chmod +x "$d/hook"
}
own_case() {  # own_case <name> <want: pushed|refused>
  local n="$1" want="$2" d="$TMP/own-$1" st=0 got=refused
  rm -rf "$d"; mkdir -p "$d/own/scripts"; git init -q --bare "$d/remote.git"; git init -q "$d/own"
  sed -e "s|@TARGETS@|test|" -e "s|@STACK@||" "$ROOT/stacks/make/check.sh" > "$d/own/scripts/check.sh"; chmod +x "$d/own/scripts/check.sh"
  (cd "$d/own" && sh_runner && printf 'add\n' > tests.txt && : > broken.txt && git add -A && git commit -qm base \
    && git remote add origin "$d/remote.git" && git push -q origin main && git fetch -q origin \
    && git checkout -q -b feat && printf 'add\nmul\n' > tests.txt && git add -A && git commit -qm change)
  hook_push "$d"; cp "$d/hook" "$d/own/.git/hooks/pre-push"
  case "$n" in
    ordinary) (cd "$d" && git --git-dir=own/.git --work-tree=own push -q origin feat) > "$d/push.log" 2>&1 || st=$? ;;
    symlink) ln -s "$d/own" "$d/alias"; (cd "$d/own" && GIT_DIR="$d/alias/.git" git push -q origin feat) > "$d/push.log" 2>&1 || st=$? ;;
    outer)
      mv "$d/own/.git" "$d/dot.git"; mkdir -p "$d/outer/home"; mv "$d/own"/* "$d/outer/home/"
      git --git-dir="$d/dot.git" config core.bare false; git --git-dir="$d/dot.git" config core.worktree "$d/outer/home"
      (cd "$d/outer" && git init -q && git add -A && git commit -qm outer)
      (cd "$d/dot.git" && git --git-dir=. push -q origin feat) > "$d/push.log" 2>&1 || st=$? ;;
  esac
  [ "$st" != 0 ] || got=pushed
  if [ "$got" = "$want" ] && { [ "$want" = pushed ] || grep -q 'REFUSED: GIT_DIR names' "$d/push.log"; }; then ok "hook under sh, $n: $want"
  else fail "hook under sh, $n: $got, wanted $want"; tail -6 "$d/push.log" | sed 's/^/    /'; fi
}
own_case outer refused; own_case ordinary pushed; own_case symlink pushed
# A repository git cannot open (safe.directory): git's own words come through (stderr is not silenced), and no
# message of ours says there is none.
if ! grep -qE 'tp_[abt]=.*2>/dev/null|no repository' "$ROOT/install.sh" "$ROOT/local/run.sh" "$ROOT"/stacks/*/check.sh; then ok "git's own words come through when it finds no repository"
else fail "a refusal silences git or says there is no repository"; fi
# Each gate, once, with a GIT_DIR naming a repository other than the one it sits in: refused, nothing run.
for st in go python node make; do
  gd="$TMP/gate-foreign-$st"; rm -rf "$gd"; mkdir -p "$gd/r/scripts"; git init -q "$gd/r"; git init -q "$gd/other"
  sed -e "s|@TARGETS@|test|" -e "s|@STACK@||" "$ROOT/stacks/$st/check.sh" > "$gd/r/scripts/check.sh"; chmod +x "$gd/r/scripts/check.sh"
  gout="$(cd "$gd/r" && GIT_DIR="$gd/other/.git" ./scripts/check.sh 2>&1 || true)"
  case "$gout" in "REFUSED: GIT_DIR names $gd/other/.git, which is not the repository of the folder judged"*) ok "$st gate: a foreign GIT_DIR is refused";; *) fail "$st gate: a foreign GIT_DIR: $gout";; esac
  # Started from the other folder: the gate judges the folder it sits in, not the one it is started from.
  gout="$(cd "$gd/other" && GIT_DIR="$gd/other/.git" ../r/scripts/check.sh 2>&1 || true)"
  case "$gout" in "REFUSED: GIT_DIR names $gd/other/.git, which is not the repository of the folder judged"*) ok "$st gate: a foreign GIT_DIR is refused, started from that repository too";; *) fail "$st gate: a foreign GIT_DIR, started from that repository: $gout";; esac
  # Its own GIT_DIR passes, and its own folder is judged: from another folder, and by a path without ./ with CDPATH
  # set, where a cd prints the folder it went to and can go to another repository with the same folders.
  # shellcheck disable=SC2016  # expanded by the block, not here
  { sed '/^tp_a=/,/^fi$/!d' "$gd/r/scripts/check.sh"; grep '^cd -P ' "$gd/r/scripts/check.sh"; echo 'echo "judged $(pwd -P)"'; } > "$gd/r/scripts/block.sh"
  mkdir "$gd/other/scripts"; own="judged $(cd "$gd/r" && pwd -P)"
  gout="$(cd "$gd/other" && GIT_DIR="$gd/r/.git" bash ../r/scripts/block.sh 2>&1 || true)"
  if [ "$gout" = "$own" ]; then ok "$st gate: its own GIT_DIR passes from another folder"; else fail "$st gate: its own GIT_DIR, from another folder: $gout"; fi
  for cdp in . "$gd/other"; do
    gout="$(cd "$gd/r" && CDPATH="$cdp" GIT_DIR="$gd/r/.git" bash scripts/block.sh 2>&1 || true)"
    if [ "$gout" = "$own" ]; then ok "$st gate: its own GIT_DIR passes with CDPATH=${cdp##*/}, its own folder judged"; else fail "$st gate: its own GIT_DIR, with CDPATH=${cdp##*/}: $gout"; fi
  done
  # A gate in a folder of no repository, started with a GIT_DIR: refused.
  mkdir -p "$gd/none/scripts"; cp "$gd/r/scripts/block.sh" "$gd/none/scripts/"
  gout="$(cd "$gd/none" && GIT_CEILING_DIRECTORIES="$gd" GIT_DIR="$gd/other/.git" bash scripts/block.sh 2>&1 || true)"
  case "$gout" in *"REFUSED: GIT_DIR names $gd/other/.git"*"git found none there"*) ok "$st gate: a GIT_DIR and a folder of no repository are refused";; *) fail "$st gate: a GIT_DIR and a folder of no repository: $gout";; esac
done
# The gates share their lines: the same block in all four, and the hook and the runner use the same message.
gate_block() { sed -n '/^tp_a=/,/^fi$/p' "$ROOT/stacks/$1/check.sh"; }
for st in python node make; do
  if [ "$(gate_block go)" = "$(gate_block $st)" ] && [ -n "$(gate_block go)" ]; then ok "$st gate: the same refusal lines as go's"
  else fail "$st gate: the refusal lines differ from go's"; fi
done
for f in install.sh local/run.sh; do
  if [ "$(grep -F 'echo "REFUSED: GIT_DIR names' "$ROOT/$f" | sed 's/^ *//')" = "$(grep -F 'echo "REFUSED: GIT_DIR names' "$ROOT/stacks/go/check.sh" | sed 's/^ *//')" ]; then ok "$f: the same refusal message as the gates"
  else fail "$f: the refusal message differs from the gates'"; fi
done
for st in go python node make; do
  if grep -qE '^unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY$' "$ROOT/stacks/$st/check.sh" \
    && ! grep -q 'unset.*GIT_CONFIG' "$ROOT/stacks/$st/check.sh"; then ok "$st gate takes off git's own variables"
  else fail "$st gate takes off git's own variables"; fi
done

downgrades
TP_END=1
echo
if [ "$fails" = 0 ]; then echo "all stack gate tests passed"; else echo "$fails stack gate test(s) FAILED"; exit 1; fi
