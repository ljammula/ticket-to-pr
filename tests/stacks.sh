#!/usr/bin/env bash
# Tests for the stack gates (stacks/*/check.sh): throwaway repos, a base commit and a change, the
# gate run with LINT_BASE=HEAD as the runner runs it. Offline by default (the make gate with a
# test runner made of shell); --live also runs the Go, Node, Python and make gates in the box
# (docker, the image TP_IMAGE, and a network that reaches the Go, npm and PyPI registries).
# STACKS_WHERE=host runs the live gates on this machine instead (its go, golangci-lint, node and uv),
# as a pre-push hook does: the way to try them under the Mac's bash 3.2.
#   bash tests/stacks.sh [--live]
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
[ -z "${STACKS_KEEP:-}" ] || { trap - EXIT; echo "repos and logs kept in $TMP"; }
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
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
# go_test, offline with a stub go: a failure that passes on a rerun passes with a FLAKY note; a test
# that keeps failing, a build failure or a reported race fails at once or after the reruns.
mkdir -p "$TMP/stubgo"
cat > "$TMP/stubgo/go" <<'SH'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_COUNT"
fail='{"Action":"output","Package":"p","Test":"TestT","Output":"--- FAIL: TestT\n"}
{"Action":"fail","Package":"p","Test":"TestT"}
{"Action":"output","Package":"p","Output":"FAIL\tp\t0.1s\n"}
{"Action":"fail","Package":"p"}'
case "$STUB_MODE" in
  flaky) [ "$n" -ge 2 ] || { echo "$fail"; exit 1; } ;;
  broken) echo "$fail"; exit 1 ;;
  build) echo '{"Action":"output","Package":"p","Output":"FAIL\tp [build failed]\n"}'; echo '{"Action":"fail","Package":"p"}'; exit 1 ;;
  race) echo '{"Action":"output","Package":"p","Test":"TestT","Output":"WARNING: DATA RACE\n"}'; echo "$fail"; exit 1 ;;
esac
echo '{"Action":"run","Package":"p","Test":"TestT"}'; echo '{"Action":"pass","Package":"p","Test":"TestT"}'
echo '{"Action":"output","Package":"p","Output":"ok  \tp\t0.1s\n"}'; echo '{"Action":"pass","Package":"p"}'
SH
chmod +x "$TMP/stubgo/go"
for st in go make; do
  for mode in flaky:0:3:FLAKY broken:1:3:failed build:1:1:failed race:1:1:failed; do
    IFS=: read -r md want runs text <<< "$mode"; rm -f "$TMP/stubgo/count"
    out="$(cd "$TMP" && PATH="$TMP/stubgo:$PATH" STUB_MODE="$md" STUB_COUNT="$TMP/stubgo/count" bash -c \
      'set -euo pipefail; eval "$(sed -n -e "/^note()/p" -e "/^gotest_text()/,/^}/p" -e "/^GO_TEST_RERUNS=/,/^}/p" "$1")"; go_test . "$2/t.json" ./... || exit $?' _ "$ROOT/stacks/$st/check.sh" "$TMP" 2>&1)"; got=$?
    [ "$md" = flaky ] && runs=2
    if [ "$got" = 0 ] && [ "$want" = 0 ] || { [ "$got" != 0 ] && [ "$want" = 1 ]; }; then
      if [ "$(cat "$TMP/stubgo/count")" = "$runs" ] && case "$out" in *"$text"*) true ;; *) false ;; esac
      then ok "go_test ($st): $md: status, $runs run(s), says $text"
      else fail "go_test ($st): $md: $(cat "$TMP/stubgo/count") runs"; printf '%s\n' "$out" | tail -4 | sed 's/^/    /'; fi
    else fail "go_test ($st): $md: status $got"; printf '%s\n' "$out" | tail -4 | sed 's/^/    /'; fi
  done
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
gate "make, no stack: renumbered TAP output is not a new failure" 0 "no new failing test" make: mk_moved host
gate "make, no stack: red base naming no tests: fails, says why"  1 "cannot tell whether this change adds failures" make: mk_blind host
gate "make, no stack: green base, still green: passes"           0 "ALL CHECKS PASSED" make: mk_green host
gate "make, no stack: --gate-only on a red base: passes"         0 "TP-NOTE: OLD FAILURE, NOT JUDGED: make test" make: mk_clean host
gate "make: a target that runs git passes on the base copy (a git checkout)" 1 "make test passes on the base and fails with this change" make: mk_git host
# The base copy holds what the checkout holds besides the change: the kit's gate, which only
# .git/info/exclude hides (the base commit lacks it). A check that sees it fails on both.
mk_kit() { if [ "$1" = base ]; then echo scripts/check.sh >> .git/info/exclude
    printf 'test:\n\t@if [ -e scripts/check.sh ]; then echo "not ok 1 - kit"; else echo "ok 1 - kit"; fi; echo "not ok 2 - old"; exit 1\n' > Makefile
  else echo change > f.txt; fi; }
gate "make: the base copy holds the kit's excluded gate too: not a new failure" 0 "no new failing test" make: mk_kit host

# --- live: the stack gates in the box --------------------------------------------------------
if [ "${1:-}" = --live ]; then
  # shellcheck source=local/lib/box.sh
  . "$ROOT/local/lib/box.sh"
  IMAGE="${TP_IMAGE:-ticket-to-pr-agent:5}"; BOX_CACHE=tp-stacks-test
  ensure_cache "$BOX_CACHE" >/dev/null 2>&1 || fail "live: docker volume"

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
  gate "make (Go): the stand-in tests run in a nested module" 1 "two is not three" make:go mk_go_sub
  gate "  ... and say they stood in"                          1 "TP-NOTE: go test -race in each judged module ran instead" make:go mk_go_sub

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
fi

downgrades
echo
if [ "$fails" = 0 ]; then echo "all stack gate tests passed"; else echo "$fails stack gate test(s) FAILED"; exit 1; fi
