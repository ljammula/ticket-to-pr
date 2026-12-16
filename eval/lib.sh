#!/usr/bin/env bash
# Sourced by eval/prepare.sh and eval/score.sh (after local/lib/guard.sh): which files are the tests',
# and how scoring reads a failed go test run.

# support [-v] <paths on stdin>: the paths guard.sh's test_kind calls a test, a test helper or test
# data (tests/__init__.py, a testutil package, testdata/, snapshots), or with -v the others. The same
# rule as the guard's, so the eval hides and resets what the guard protects. No subshell per path:
# test_kind prints its kind and a newline, or nothing.
support() {
  local f v=0; [ "${1:-}" != -v ] || v=1
  while IFS= read -r f; do [ -z "$f" ] || { printf '%s\t' "$f"; test_kind "$f"; echo; }; done \
    | awk -F'\t' -v v="$v" 'NF == 2 && (($2 == "") == v) { print $1 }'
}

# go_failed: `go test -json` output on stdin (other lines are ignored): "<package> <Test>" for each
# top-level test that failed, or that was still running when its package failed with none failed;
# "<package>" alone for a failed package that names no test. The Go gate's failed_tests
# (stacks/go/check.sh), so scoring reruns what the gate would.
go_failed() {
  awk 'function f(k) { return match($0, "\"" k "\":\"[^\"]*\"") ? substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
       { a = f("Action"); p = f("Package"); r = f("Test"); t = r; sub(/\/.*/, "", t) }
       t != "" && a == "fail" { bad[p " " t] = 1 }
       t != "" && t == r && a == "run" { live[p " " t] = 1 }
       t != "" && t == r && (a == "pass" || a == "fail" || a == "skip") { delete live[p " " t] }
       t == "" && a == "fail" { pf[p] = 1 }
       END { for (k in bad) { print k; split(k, x, " "); n[x[1]] = 1 }
             for (k in live) { split(k, x, " "); if ((x[1] in pf) && !(x[1] in n)) { print k; l[x[1]] = 1 } }
             for (p in pf) if (!(p in n) && !(p in l)) print p }' | sort -u
}

# flaky_listed: a .ticket-to-pr/flaky-tests on stdin, as "<import path> <Test>" or "* <Test>" (any
# package) lines: the tests a person set aside as flaky (the Go gate's quarantine_list).
flaky_listed() {
  awk '{ sub(/#.*/, "") }
    NF == 1 && $1 ~ /^(Test|Example|Fuzz|Benchmark)([A-Z0-9_][A-Za-z0-9_]*)?$/ { print "* " $1 }
    NF == 2 && $2 ~ /^(Test|Example|Fuzz|Benchmark)([A-Z0-9_][A-Za-z0-9_]*)?$/ { print $1 " " $2 }'
}
