#!/usr/bin/env bash
# shellcheck extended-analysis=false  # these tests source the whole runner; the full analysis needs over 3 GB
# --gate-only --prove (local/lib/prove.sh, prove.py), offline: what is planted in which repo, and the verdict
# on gates that catch it, miss it or stop earlier. The gate runs on this machine in place of the box, and
# the tests it runs are real ones where the tool is here (python3 always; go, node when installed).
#   bash tests/prove.sh
set -uo pipefail
unset TP_CHECK_QUIET TICKET_AUTHOR_CHECK LINT_BASE

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg" TP_HOME="$TMP/home"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want text: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# repo <file=text>...: a repo with those files committed; its path in $R.
repo() {
  local f; R="$(mktemp -d "$TMP/r.XXXXXX")"; git init -q "$R"
  for f in "$@"; do mkdir -p "$R/$(dirname "${f%%=*}")"; printf '%b' "${f#*=}" > "$R/${f%%=*}"; done
  [ ! -f "$R/scripts/check.sh" ] || chmod +x "$R/scripts/check.sh"
  git -C "$R" add -A; git -C "$R" commit -qm base
}
# planned: what prove.py prints for $R; the planted files go to $R.planted.
planned() { mkdir -p "$R.planted"; python3 "$ROOT/local/lib/prove.py" "$R" "$(git -C "$R" rev-parse 'HEAD^{tree}')" "$R.planted"; }

# --- what is planted, and where ---------------------------------------------------------------------
GO='package calc_test\n\nimport "testing"\n\nfunc TestA(t *testing.T) {}\n'
repo "calc/a_test.go=$GO" "calc/b_test.go=$GO" "other/c_test.go=$GO" 'vendor/v/v_test.go=package v\n'
check "Go: beside the folder with the most tests; the others are named, a vendored one is not" "$(planned)" $'Go\tcalc/zz_ticket_to_pr_test.go\tother'
has   "Go: in that test's package" "$(cat "$R.planted/Go")" "package calc_test"
repo "calc/a_test.go=//go:build linux\n\n$GO"
check "Go: a test with a build tag: not tried, says why" "$(planned)" $'Go\t-\tcalc/a_test.go has a build tag'
repo 'e2e/test_a.py=' 'e2e/test_b.py=' 'tests/test_a.py=' 'src/x.py='
check "Python: not in the e2e folder, though it holds more" "$(planned)" $'Python\ttests/test_ticket_to_pr.py\te2e'
repo 'pkg/a_test.py='
check "Python: named as the repo names its tests" "$(planned)" $'Python\tpkg/ticket_to_pr_test.py\t'
repo 'main.py=' 'eslint.config.js='
check "code with no test: not tried; a lone config file is no language" "$(planned)" $'Python\t-\tno test file found to plant one beside'
repo 'README.md=x'
check "no code: nothing" "$(planned)" ""
js() { repo "package.json=$1" "web/a.test.$2=$3"; planned; cat "$R.planted/JavaScript" 2>/dev/null; }
check "Vitest, by the test's import; its quotes and no semicolons" "$(js '{}' tsx "import { it } from 'vitest'\n")" \
  $'JavaScript\tweb/ticket-to-pr.test.tsx\t\nimport { it } from \'vitest\'\n\nit(\'ticket-to-pr: planted, it must fail\', () => {\n  throw new Error([\'ticket-to-pr\', \'planted\'].join(\'-\'))\n})'
has   "Jest, by the test script: its globals" "$(js '{"scripts":{"test":"jest --ci"}}' js 'test("a", () => {});\n')" $'JavaScript\tweb/ticket-to-pr.test.js\t\nit("ticket-to-pr: planted'
has   "node --test, with require where the test uses it" "$(js '{"scripts":{"test":"node --test"}}' js 'const { it } = require("node:test");\n')" 'const { it } = require("node:test");'
check "another runner: not tried, says why" "$(js '{"scripts":{"test":"mocha"}}' js 'it("a", () => {});\n')" \
  $'JavaScript\t-\tthe runner of web/a.test.js is not Jest, Vitest or node --test'
check "the message is in no planted source" "$(grep -rl "$PROVE_MARK" "$TMP"/r.*.planted)" ""

# --- the verdicts: prove on real gates, run on this machine in place of the box ----------------------
# shellcheck disable=SC2329,SC2317  # called by prove
gate_run() {
  echo "$1" >> "$TMP/gate-runs"; (cd "$1/work" && git status --porcelain -uall > "$1/change" && LINT_BASE=HEAD ./scripts/check.sh) > "$1/gate.log" 2>&1
}
EGRESS=off
# proven: prove on $R: its exit status, then what it says.
proven() {
  local out st run="$R.run"; mkdir -p "$run"
  out="$( (prove "$R" "$run" "$(git -C "$R" rev-parse HEAD)" "$(git -C "$R" rev-parse 'HEAD^{tree}')") 2>&1)"; st=$?
  printf '%s\n%s\n' "$st" "$out"
}
SH='#!/bin/sh\nset -e\n'
T='import unittest\n\n\nclass A(unittest.TestCase):\n    def test_a(self):\n        pass\n\n\nif __name__ == "__main__":\n    unittest.main()\n'
py() { repo "scripts/check.sh=$SH$1" "tests/test_a.py=$T"; }

py 'echo "== tests"\npython3 -m unittest discover -s tests\n'; out="$(proven)"
check "a good gate: caught, exit 0" "$(sed -n '1p;$p' <<< "$out")" $'0\nprove Python: caught'
check "  the test was the only change, not committed" "$(cat "$R.run/prove-1/change")" "A  tests/test_ticket_to_pr.py"
check "  the checkout is as it was" "$(git -C "$R" status --porcelain --ignored)" ""
py 'echo "== tests"\npython3 tests/test_a.py\n'; out="$(proven)"
check "a gate that runs one test file: exit 1" "$(head -1 <<< "$out")" 1
has   "  NOT CAUGHT, and what to look at" "$out" "prove Python: NOT CAUGHT: the gate passed and its log does not show the test. Look at which files or folders"
py 'python3 -m unittest discover -s tests || true\n'; out="$(proven)"
has   "a gate that drops the tests' exit status: NOT CAUGHT, says so" "$out" "NOT CAUGHT: the test ran and failed, and the gate passed all the same"
py 'echo "== lint"\nif grep -rn ticket-to-pr tests; then exit 1; fi\necho "== tests"\npython3 -m unittest discover -s tests\n'; out="$(proven)"
check "a gate that stops at lint and prints the planted lines: not caught is not claimed, exit 0" "$(head -1 <<< "$out")" 0
has   "  not tried, and the step it stopped at" "$out" "prove Python: not tried: the gate stopped earlier, at: lint"
repo "scripts/check.sh=${SH}exit 0\n" 'main.py='; : > "$TMP/gate-runs"; out="$(proven)"
check "nothing to plant beside: no run of the gate" "$(head -1 <<< "$out")|$(wc -l < "$TMP/gate-runs" | tr -d ' ')" "0|0"

# The planted tests under the real tools, where they are installed.
if command -v go >/dev/null 2>&1; then
  repo "scripts/check.sh=${SH}test -z \"\$(gofmt -l .)\"\ngo vet ./...\ngo test ./...\n" 'go.mod=module ex.com/p\n\ngo 1.21\n' "calc/a.go=package calc\n" "calc/a_test.go=$GO"
  has "go test: gofmt and vet pass it, and it is caught" "$(GOFLAGS=-mod=mod GOPROXY=off proven)" "prove Go: caught"
else echo "(no go here: the planted Go test was not run)"; fi
if command -v node >/dev/null 2>&1; then
  for kind in 'mjs=import { it } from "node:test";\nit("a", () => {});\n' 'cjs=const { it } = require("node:test");\nit("a", () => {});\n'; do
    repo "scripts/check.sh=${SH}node --test\n" 'package.json={"scripts":{"test":"node --test"}}' "test/a.test.${kind%%=*}=${kind#*=}"
    has "node --test (${kind%%=*}): caught" "$(proven)" "prove JavaScript: caught"
  done
else echo "(no node here: the planted node --test was not run)"; fi

# --- the command ------------------------------------------------------------------------------------
check "--prove without --gate-only is refused" "$("$ROOT/local/run.sh" --prove "$R" 2>&1 | tail -1 | grep -c -- '--prove goes with --gate-only')" 1

TP_END=1
echo
[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
