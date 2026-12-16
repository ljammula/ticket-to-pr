#!/usr/bin/env bash
# Sourced by eval/prepare.sh and eval/score.sh (after local/lib/guard.sh): which files are the tests'.

# support [-v] <paths on stdin>: the paths guard.sh's test_kind calls a test, a test helper or test
# data (tests/__init__.py, a testutil package, testdata/, snapshots), or with -v the others. The same
# rule as the guard's, so the eval hides and resets what the guard protects. No subshell per path:
# test_kind prints its kind and a newline, or nothing.
support() {
  local f v=0; [ "${1:-}" != -v ] || v=1
  while IFS= read -r f; do [ -z "$f" ] || { printf '%s\t' "$f"; test_kind "$f"; echo; }; done \
    | awk -F'\t' -v v="$v" 'NF == 2 && (($2 == "") == v) { print $1 }'
}
