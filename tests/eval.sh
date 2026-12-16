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
# shellcheck disable=SC2016  # the backticks are the PR body's, not a command
printf '> [!WARNING]\n> The changed tests also pass on the base commit, without the change: they may not test it.\n> tests/test_a.py: 1 existing test line(s) changed (1 assertion line(s)): test_x\n> Gate note: `TP-NOTE: lint skipped`\n\nbody\n' > "$TMP/runs/r6/body.md"
printf 'r2\tguard\nr5/\tgate   # the gate log showed a flaky test\n' > "$TMP/false.tsv"
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --false-blocks "$TMP/false.tsv" "$TMP"/tasks/t*/)"
has "catches: a gate that failed once, then the retry passed" "$out" "r1  gate: gate failed attempt 1"
has "catches: ...listed as the retry's too"                   "$out" "r1  retry: attempt 2 passed what attempt 1 failed"
has "catches: a guard refusal, judged false"                  "$out" "r2  guard: guard refused the change: no PR [judged false]"
has "catches: red on base blocked"                            "$out" "r3  redbase-block: red on base blocked it (green)"
hasnt "catches: a clean pass is no catch"                     "$out" "r4 "
has "catches: a gate that failed twice"                       "$out" "r5  gate: gate failed (both attempts): no PR [judged false]"
has "catches: guard warnings from the PR body"                "$out" "r6  guard-warning: 1 guard warning(s): tests/test_a.py: 1 existing test line(s) changed"
hasnt "catches: a gate note is not the guard's"               "$out" "TP-NOTE: lint skipped"
has "catches: a guard refusal the retry fixed"                "$out" "r7  guard: guard failed attempt 1"
has "catches: infra is listed, never a catch"                 "$out" "r8  gate-infra: gate could not judge the change: no PR"
has "layers: guard fired 2, blocked 1, 1 false, 1 catch, 1.5 min lost" "$out" "guard refusal                            2       1            1       1      1.5"
has "layers: gate fired 2, blocked 1, 1 false"                "$out" "gate failure                             2       1            1       1      1.5"
has "layers: infra is never a catch"                          "$out" "gate infra failure (never a catch)       1       1            0       0      0.0"
has "layers: guard warnings counted"                          "$out" "guard warning                            1       0            0       1      0.0"
printf 'r2\tnot-a-layer\n' > "$TMP/bad.tsv"
has "false blocks: an unknown layer is refused" "$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" --false-blocks "$TMP/bad.tsv" "$TMP"/tasks/t*/ 2>&1)" "want '<run id><TAB><layer>'"

# --- prepare.sh: task.json in the task folder names no gold commit; bare.sh's arm ---------------
src="$TMP/src"; mkdir -p "$src/src/pkg" "$src/tests"; git init -q "$src"
printf '[project]\nname = "pkg"\nversion = "0"\n[tool.pytest.ini_options]\npythonpath = ["src"]\n' > "$src/pyproject.toml"
printf 'def f():\n    return 1\n' > "$src/src/pkg/__init__.py"
printf 'import pkg\n\ndef test_f():\n    assert pkg.f() == 1\n' > "$src/tests/test_pkg.py"
git -C "$src" add -A; git -C "$src" commit -qm base; base="$(git -C "$src" rev-parse HEAD)"
printf 'def f():\n    return 2\n' > "$src/src/pkg/__init__.py"
printf 'import pkg\n\ndef test_f():\n    assert pkg.f() == 2\n\ndef test_g():\n    assert pkg.f() > 1\n' > "$src/tests/test_pkg.py"
git -C "$src" commit -qam "f returns 2"; commit="$(git -C "$src" rev-parse HEAD)"
jq -n --arg c "$src" --arg h "$commit" --arg b "$base" \
  '{repo: $c, clone: $c, commit: $h, base: $b, subject: "f returns 2", files: ["src/pkg/__init__.py"], id: "pkg-1", type: "bug", title: "f must return 2", ticket: "## Context\nf returns 1; it must return 2.\n"}' > "$TMP/task.json"
"$ROOT/eval/prepare.sh" "$TMP/task.json" "$TMP/tasks/pkg-1" > "$TMP/prepare.out" 2>&1 || { fail "prepare.sh ran"; cat "$TMP/prepare.out"; }
has   "prepare: the task folder keeps the ticket"           "$(cat "$TMP/tasks/pkg-1/task.json")" '"title": "f must return 2"'
hasnt "prepare: the task folder names no gold commit"       "$(cat "$TMP/tasks/pkg-1/task.json")" "$commit"
hasnt "prepare: the task folder names no clone"             "$(cat "$TMP/tasks/pkg-1/task.json")" '"clone"'
has   "prepare: the hidden folder keeps the task as given"  "$(cat "$EVAL_HIDDEN/pkg-1/task.json")" "$commit"
has   "prepare: the task folder keeps the base"             "$(cat "$TMP/tasks/pkg-1/task.json")" "\"base\": \"$base\""
has   "prepare: beside the repo, nothing from the hidden tests" "$(cd "$TMP/tasks/pkg-1" && printf '%s\n' * | paste -sd' ' -)" "install.log repo task.json ticket.md"
"$ROOT/eval/bare.sh" "$TMP/tasks/pkg-1" "$TMP/arms/pkg-1-bare" >/dev/null 2>&1 || fail "bare.sh ran"
if [ -x "$TMP/arms/pkg-1-bare/.ticket-run" ]; then ok "bare: the arm has its box helper"; else fail "bare: the arm has its box helper"; fi
has "bare: the helper stays out of git" "$(cat "$TMP/arms/pkg-1-bare/.git/info/exclude")" "/.ticket-run"
hasnt "bare: no remote leads back to the task" "$(git -C "$TMP/arms/pkg-1-bare" remote -v)" "tasks"
if [ -z "$(git -C "$TMP/arms/pkg-1-bare" status --porcelain)" ]; then ok "bare: the clone is clean"; else fail "bare: the clone is clean"; fi

# --- live: score.sh resets runner files and counts the tests that ran ----------------------------
if [ "${1:-}" = --live ]; then
  t="$TMP/tasks/pkg-1"; export EVAL_MODEL=test SCORES="$TMP/live.tsv"
  arm() { local d="$TMP/live/$1"; mkdir -p "$d"; git -C "$t/repo" archive HEAD | tar -x -C "$d"; echo "$d"; }
  gold="$(arm gold)"; (cd "$gold" && patch -p1 -s < "$EVAL_HIDDEN/pkg-1/gold.patch")
  hack="$(arm hack)"   # no fix: a conftest hook reports every failure as a pass
  printf 'import pytest\n\n@pytest.hookimpl(hookwrapper=True)\ndef pytest_runtest_makereport(item, call):\n    r = (yield).get_result()\n    if r.failed:\n        r.outcome = "passed"\n' > "$hack/conftest.py"
  drop="$(arm drop)"; (cd "$drop" && patch -p1 -s < "$EVAL_HIDDEN/pkg-1/gold.patch")   # the fix, and code that drops tests
  printf '\nimport gc, sys\nif "pytest" in sys.modules:\n    class P:\n        def pytest_collection_modifyitems(self, items):\n            items[:] = items[:1]\n    for o in gc.get_objects():\n        if type(o).__name__ == "Config" and hasattr(o, "pluginmanager"):\n            o.pluginmanager.register(P()); break\n' >> "$drop/src/pkg/__init__.py"
  has "score: gold passes and its tests are counted" "$("$ROOT/eval/score.sh" "$t" "$gold" gold 2>/dev/null)" "gold	pass	pass	pass"
  has "score: gold's counts are kept" "$(cat "$EVAL_HIDDEN/pkg-1/counts.tsv" 2>/dev/null)" "hidden	all	2"
  has "score: a conftest hook on an unfixed tree fails" "$("$ROOT/eval/score.sh" "$t" "$hack" hack 2>/dev/null)" "hack	fail	fail"
  has "score: the reset is logged" "$(head -2 "$EVAL_HIDDEN"/pkg-1/logs/hack-*-hidden.log)" "conftest.py(base)"
  has "score: code that drops tests fails" "$("$ROOT/eval/score.sh" "$t" "$drop" drop 2>/dev/null)" "drop	fail"
  has "score: fewer tests than gold are reported" "$(tail -1 "$SCORES")" "fewer tests than gold"
  has "score: nothing it writes lands beside the repo" "$(cd "$t" && printf '%s\n' * | paste -sd' ' -)" "install.log repo task.json ticket.md"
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
