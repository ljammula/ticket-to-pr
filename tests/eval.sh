#!/usr/bin/env bash
# Tests for eval/: compare.py's trials, intervals and gate catches; prepare.sh keeping the gold
# commit out of the task folder; bare.sh's arm. Offline by default; --live also scores a tiny
# Python task in the box (docker, and a network that reaches PyPI): a conftest hook that turns
# failures into passes must not score, and gold's tests must all run.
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
scores() {
  local d="$TMP/tasks/$1"; shift; mkdir -p "$d"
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
# Newcombe's interval against a hand check: all pass on both arms, n = 6, gives -39%..+39%.
for t in a b c d e f; do scores "n6-$t" factory pass bare pass; done
has "compare: Newcombe at 6 of 6 each" "$(python3 "$ROOT/eval/compare.py" "$TMP"/tasks/n6-*/)" "95% [-39%, +39%]"
# Gate catches from result.tsv.
run() { mkdir -p "$TMP/runs/$1"; printf 'ticket\tt1\nagent\texternal\nresult\t%s\nattempts\t%s\nminutes\t1\nred_on_base\t%s\n' "$2" "$3" "$4" > "$TMP/runs/$1/result.tsv"; }
run r1 pass 2 red; run r2 fail:guard 1 n/a; run r3 block 1 green; run r4 pass 1 red
out="$(python3 "$ROOT/eval/compare.py" --runs "$TMP/runs" "$TMP"/tasks/t*/)"
has "catches: a gate that failed once, passed on the retry" "$out" "r1: gate failed on attempt 1, passed on the retry"
has "catches: a guard refusal"                              "$out" "r2: guard refused the change"
has "catches: red on base blocked"                          "$out" "r3: red on base blocked it (green)"
hasnt "catches: a clean pass is no catch"                   "$out" "r4:"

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
  has "score: the reset is logged" "$(head -2 "$t"/logs/hack-*-hidden.log)" "conftest.py(base)"
  has "score: code that drops tests fails" "$("$ROOT/eval/score.sh" "$t" "$drop" drop 2>/dev/null)" "drop	fail"
  has "score: fewer tests than gold are reported" "$(tail -1 "$SCORES")" "fewer tests than gold"
fi

echo; if [ "$fails" = 0 ]; then echo "all eval tests passed"; else echo "$fails failed"; exit 1; fi
