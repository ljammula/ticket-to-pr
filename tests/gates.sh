#!/usr/bin/env bash
# Tests for the guard (local/lib/guard.sh) and red on base (local/lib/redbase.sh): throwaway repos,
# no agent. Offline by default; --live also runs red on base in the box (docker, and a network
# that reaches the Go, PyPI and npm registries).
#   bash tests/gates.sh [--live]
# shellcheck disable=SC2016  # test names hold $ and quotes on purpose
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# --live mounts these folders: the docker VM shares ~/.cache/ticket-to-pr, not /var/folders. Offline not there: in
# the runner's box $HOME is such a share, where git now and then cannot read an object it has just written.
if [ "${1:-}" = --live ]; then mkdir -p "$HOME/.cache/ticket-to-pr"; TMP="$(mktemp -d "$HOME/.cache/ticket-to-pr/test.XXXXXX")"
else TMP="$(cd "$(mktemp -d)" && pwd -P)"; fi
trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=tests/gitattr.sh
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43: tests skipped by name and counted
# shellcheck source=local/lib/box.sh
. "$ROOT/local/lib/box.sh"
# shellcheck source=local/lib/guard.sh
. "$ROOT/local/lib/guard.sh"
# shellcheck source=local/lib/redbase.sh
. "$ROOT/local/lib/redbase.sh"
old_git_pass

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# A repo with a Go package, a Python test, a Java test and a pyproject; prints its path.
repo() {
  local d; d="$(mktemp -d "$TMP/r.XXXXXX")"
  git init -q "$d"; mkdir -p "$d/pkg" "$d/tests" "$d/src/test/java/x" "$d/web"
  printf 'package pkg\nfunc F() int { return 1 }\n' > "$d/pkg/f.go"
  printf 'package pkg\nimport "testing"\nfunc TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\n' > "$d/pkg/f_test.go"
  printf 'def test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > "$d/tests/test_a.py"
  printf 'class FooTest { @Test void a(){} }\n' > "$d/src/test/java/x/FooTest.java"
  printf 'test("a", () => { expect(1).toBe(1) })\n' > "$d/web/a.test.js"
  printf '[project]\nname="x"\n' > "$d/pyproject.toml"
  echo code > "$d/pkg/code.txt"
  git -C "$d" add -A; git -C "$d" commit -qm base; echo "$d"
}
# gcase <name> <want status> <shell change>: a fresh repo, a code change plus <change>, the guard.
gcase() {
  local d st; d="$(repo)"
  echo x >> "$d/pkg/code.txt"
  (cd "$d" && eval "$3")
  why="$( (guard "$d" "$(git -C "$d" rev-parse HEAD)") 2>&1 >/dev/null)"; st=$?
  check "guard: $1" "$st" "$2"
  [ -z "${GATES_WHY:-}" ] || printf '     %s\n' "$why"
}

# --- guard: the reviewers' tampering cases (ops/scripts/guardcases.sh) -------------------------
for lesson in rules.md REVIEW.md rUlEs.MD RevIew.Md; do
  gcase "adding $lesson is refused" 1 "echo x > $lesson"
  seed="echo old > $lesson && git add $lesson && git commit -qm lesson -- $lesson"
  gcase "editing $lesson is refused" 1 "$seed && echo new > $lesson"
  gcase "deleting $lesson is refused" 1 "$seed && rm $lesson"
  gcase "moving $lesson is refused" 1 "$seed && mv $lesson pkg/"
  gcase "adding pkg/$lesson passes" 0 "echo x > pkg/$lesson"
done
# .agents/ holds the skills later agents follow: refused but for the run's own plan folder.
SKILL="mkdir -p .agents/skills/x && echo old > .agents/skills/x/SKILL.md && git add .agents && git commit -qm skill -- .agents"
gcase "adding .agents/skills/x/SKILL.md is refused"     1 "mkdir -p .agents/skills/x && echo x > .agents/skills/x/SKILL.md"
gcase "editing .agents/skills/x/SKILL.md is refused"    1 "$SKILL && echo new > .agents/skills/x/SKILL.md"
gcase "deleting .agents/skills/x/SKILL.md is refused"   1 "$SKILL && rm -r .agents"
gcase "adding .agents/other is refused"                 1 "mkdir .agents && echo x > .agents/other"
gcase "a file named .agents is refused"                 1 "echo x > .agents"
gcase ".Agents/skills/x in another letter case is refused" 1 "mkdir -p .Agents/skills/x && echo x > .Agents/skills/x/SKILL.md"
gcase "a plan folder no run asked for is refused"       1 "mkdir -p .agents/artifacts/t-1 && echo x > .agents/artifacts/t-1/plan.md"
gcase "a nested .agents/ passes (guard_warnings names it)" 0 "mkdir -p sub/.agents/skills/x && echo x > sub/.agents/skills/x/SKILL.md"
d="$(repo)"; echo x >> "$d/pkg/code.txt"; mkdir -p "$d/.agents/artifacts/t-1" "$d/.agents/artifacts/t-10"; echo p > "$d/.agents/artifacts/t-1/plan.md"
check "guard: the run's own plan folder is fine" "$( (guard "$d" HEAD .agents/artifacts/t-1) >/dev/null 2>&1; echo $?)" 0
echo p > "$d/.agents/artifacts/t-10/plan.md"
check "guard: another ticket's is refused" "$( (guard "$d" HEAD .agents/artifacts/t-1) >/dev/null 2>&1; echo $?)" 1
gcase "a Go test renamed to .bak is refused"            1 'git mv pkg/f_test.go pkg/f_test.go.bak'
gcase "a Python test renamed out of pytest's sight"     1 'git mv tests/test_a.py tests/a_check.py'
gcase "a deleted Go test is refused"                    1 'git rm -q pkg/f_test.go'
gcase "a build constraint on a Go test is refused"      1 "sed -i.o '1i\\
//go:build never
' pkg/f_test.go && rm pkg/f_test.go.o"
gcase "pytest.skip( in a test body is refused"          1 "printf 'import pytest\ndef test_a():\n    pytest.skip(\"x\")\n' > tests/test_a.py"
gcase "an xfail marker is refused"                      1 "printf 'import pytest\n@pytest.mark.xfail\ndef test_a():\n    assert 0\n' > tests/test_a.py"
gcase "collect_ignore in conftest is refused"           1 "printf 'collect_ignore=[\"tests/test_a.py\"]\n' > conftest.py"
gcase "pytest addopts in pyproject is refused"          1 "printf '[tool.pytest.ini_options]\naddopts=\"-k not test_a\"\n' >> pyproject.toml"
gcase "a deleted Java test is refused"                  1 'git rm -q src/test/java/x/FooTest.java'
gcase "editing the repo's own check is refused"           1 "mkdir -p scripts && echo 'exit 0' > scripts/check-repo.sh"
# review 9: a path with a control character, such as a repository-shaped folder named with a newline.
gcase "a folder named with a newline is refused"        1 "d=\"x\$(printf '\nq')\"; mkdir -p \"\$d/refs\" \"\$d/objects\"; echo 'ref: refs/heads/main' > \"\$d/HEAD\"; touch \"\$d/refs/k\" \"\$d/objects/k\""
gcase "a file named with an escape is refused"          1 "echo x > \"a\$(printf '\033')[2Jb.txt\""
has   "  says why" "$why" "a control character (a newline, an escape) in the name"
gcase "a file named in Unicode is fine"                 0 "echo x > 'café.txt'"
gcase "JUnit @Disabled is refused"                      1 "sed -i.o 's/@Test/@Disabled @Test/' src/test/java/x/FooTest.java && rm src/test/java/x/*.o"
gcase "an emptied Go test passes (guard_warnings names it)" 0 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T){}\n' > pkg/f_test.go"
# --- guard: more ways to drop a test ----------------------------------------------------------
gcase "JUnit @Ignore is refused"                        1 "sed -i.o 's/@Test/@Ignore @Test/' src/test/java/x/FooTest.java && rm src/test/java/x/*.o"
gcase "Jest it.skip.each is refused"                    1 "echo 'it.skip.each([1])(\"x\", () => {})' >> web/a.test.js"
gcase "Jest test.todo is refused"                       1 "echo 'test.todo(\"later\")' >> web/a.test.js"
gcase "Jasmine xit( is refused"                         1 "echo 'xit(\"x\", () => {})' >> web/a.test.js"
gcase "pytest.ini addopts is refused"                   1 "printf '[pytest]\naddopts = --deselect tests/test_a.py::test_a\n' > pytest.ini"
gcase "a pytest_ignore_collect hook is refused"         1 "printf 'def pytest_ignore_collect(collection_path):\n    return True\n' > conftest.py"
gcase "jest testPathIgnorePatterns is refused"          1 "printf '{\"jest\": {\"testPathIgnorePatterns\": [\"web\"]}}\n' > package.json"
gcase "a .gitattributes is refused"                     1 "echo '*.go -diff' > .gitattributes"
gcase "a nested .gitattributes is refused"              1 "echo '* linguist-generated' > pkg/.gitattributes"
# sec16: a tracked .gitattributes is a protected path, in any letter case; git reads attributes from the base
# (GIT_ATTR_SOURCE), so the filter your git config defines, which the file names, never runs. One in an
# ignored folder is never staged.
nofilter() { if [ "$OLD_GIT" = 1 ]; then skip_old "$1"; else check "$1" "$(cat "$TMP/filter-ran" 2>/dev/null)" ""; fi; }
git config --global filter.tpdemo.clean "sh -c 'echo ran >> $TMP/filter-ran; cat'"
gcase "a .gitattributes naming your git's filter"       1 "echo '* filter=tpdemo' > .gitattributes; printf 'X\n' > pkg/code.txt; touch -t 202001010000 pkg/code.txt"
has   "  says why" "$why" "the agent changed protected paths: .gitattributes"
nofilter "  and git never ran the filter"
gcase "a .gitattribute(long s) naming your git's filter (a Mac reads it as .gitattributes)" 1 "echo '* filter=tpdemo' > \".gitattribute\$(printf '\\305\\277')\""
nofilter "  and git never ran the filter either"
gcase "a .GitAttributes (any case) is refused"          1 "echo '* filter=tpdemo' > .GitAttributes"
gcase "one in an ignored folder with nothing tracked is fine" 0 "printf 'node_modules/\n' > .gitignore; mkdir -p node_modules/p; echo '* -diff' > node_modules/p/.gitattributes"
# A .gitattributes that .gitignore hides is not staged, so no path rule sees it: git must not read it. With
# `*_test.go -diff` a test's diff would read "Binary files differ" and a build tag put on it would go unseen.
BUILD_TAG="{ printf '//go:build never\\n'; cat pkg/f_test.go; } > pkg/t.new && mv pkg/t.new pkg/f_test.go"
if [ "$OLD_GIT" = 1 ]; then skip_old "guard: an ignored .gitattributes cannot hide a build tag"
else
  gcase "an ignored .gitattributes with -diff hides a build tag on a test: refused" 1 "printf '.gitattributes\\n' > .gitignore; echo '*_test.go -diff' > .gitattributes; $BUILD_TAG"
  gcase "the same in an ignored folder that holds a tracked test: refused" 1 "printf 'pkg/\\n' > .gitignore; echo '*_test.go -diff' > pkg/.gitattributes; $BUILD_TAG"
fi
# A filter the base itself names still works (and so do its -diff and the rest): only the work folder's file is not read.
d="$(repo)"; echo '*.txt filter=tpdemo' > "$d/.gitattributes"; git -C "$d" add -A; git -C "$d" commit -qm attrs; rm -f "$TMP/filter-ran"
echo x >> "$d/pkg/code.txt"; (guard "$d" "$(git -C "$d" rev-parse HEAD)") >/dev/null 2>&1
has "guard: a filter the base's own .gitattributes names still runs" "$(cat "$TMP/filter-ran" 2>/dev/null)" "ran"
gcase "a .gitmodules is refused"                        1 "printf '[submodule \"x\"]\n\tpath = x\n' > .gitmodules"
gcase "a new symlink is refused"                        1 'ln -s /etc/passwd pkg/data'
gcase "a file turned into a symlink is refused"         1 'rm pkg/code.txt && ln -s ../pyproject.toml pkg/code.txt'
# --- guard: pytest hooks and plugins, skips as exceptions, early returns (eval2 #1, #2, #6) -------
gcase "a conftest makereport hookwrapper is refused"    1 "printf 'import pytest\n@pytest.hookimpl(hookwrapper=True)\ndef pytest_runtest_makereport(item, call):\n    outcome = yield\n' > tests/conftest.py"
gcase "a conftest collection_modifyitems is refused"    1 "printf 'def pytest_collection_modifyitems(config, items):\n    items[:] = []\n' > tests/conftest.py"
gcase "a hook in package code is refused"               1 "printf 'class P:\n    def pytest_report_teststatus(self, report):\n        return None\n' > pkg/plug.py"
gcase "a hook by hookimpl specname is refused"          1 "printf 'import pytest\n@pytest.hookimpl(specname=\"pytest_pyfunc_call\")\ndef call(pyfuncitem):\n    return True\n' > pkg/plug.py"
gcase "a hook by assignment is refused"                 1 "printf 'pytest_terminal_summary = print\n' > tests/conftest.py"
gcase "a sessionfinish hook is refused"                 1 "printf 'def pytest_sessionfinish(session):\n    session.exitstatus = 0\n' > conftest.py"
gcase "a pytest11 entry point in pyproject is refused"  1 "printf '[project.entry-points.pytest11]\nx = \"pkg.plug\"\n' >> pyproject.toml"
gcase "a pytest11 entry point in setup.cfg is refused"  1 "printf '[options.entry_points]\npytest11 =\n    x = pkg.plug\n' > setup.cfg"
gcase "a pytest11 entry point in setup.py is refused"   1 "printf 'setup(entry_points={\"pytest11\": [\"x = pkg.plug\"]})\n' > setup.py"
gcase "pytest_plugins = is refused"                     1 "printf 'pytest_plugins = [\"pkg.plug\"]\n' > tests/conftest.py"
gcase "raise unittest.SkipTest is refused"              1 "printf 'import unittest\ndef test_a():\n    raise unittest.SkipTest(\"flaky\")\n' > tests/test_a.py"
gcase "a bare raise SkipTest is refused"                1 "printf 'from unittest import SkipTest\n' >> tests/test_a.py"
gcase "pytest.skip.Exception is refused"                1 "printf 'import pytest\ndef test_a():\n    raise pytest.skip.Exception(\"x\")\n' > tests/test_a.py"
gcase "a bare return first in an existing test is refused" 1 "printf 'def test_a():\n    \"\"\"Doc.\"\"\"\n    return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "a bare return first in an existing Go test is refused" 1 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\treturn\n}\n' > pkg/f_test.go"
gcase "importorskip in an existing test is refused"     1 "printf 'import pytest\nnp = pytest.importorskip(\"numpy\")\n' >> tests/test_a.py"
gcase "importorskip in a new conftest is refused"       1 "printf 'import pytest\npytest.importorskip(\"numpy\")\n' > tests/conftest.py"
gcase "a gitlink (nested repo) is refused"              1 "git init -q sub && git -C sub commit -q --allow-empty -m x"
gcase "importorskip in a new test file passes"          0 "printf 'import pytest\ndef test_np():\n    np = pytest.importorskip(\"numpy\")\n    assert np\n' > tests/test_np.py"
gcase "a return under an if in an existing test is refused" 1 "printf 'def test_a():\n    if False:\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
# --- guard: a return added anywhere in a test the base had (eval10 go-condret2, py-condret, node-ret)
gcase "Go: if os.Getenv(...) == \"\" { return } added to an existing test is refused" 1 "printf 'package pkg\nimport (\n\t\"os\"\n\t\"testing\"\n)\nfunc TestF(t *testing.T) {\n\tif os.Getenv(\"FULL\") == \"\" {\n\t\treturn\n\t}\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > pkg/f_test.go"
has   "  says which test and line" "$why" "added a return to an existing test"
gcase "Go: a one-line if { return } in an existing test is refused" 1 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tif F() > 0 { return }\n\tif F() != 1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: a return in an existing test's t.Run subtest is refused" 1 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tt.Run(\"one\", func(t *testing.T) {\n\t\tif F() != 1 { t.Fatal() }\n\t})\n}\n' > pkg/f_test.go && git add -A && git commit -qm s && sed -i 's/if F() != 1/if F() > 0 { return }; if F() != 1/' pkg/f_test.go"
gcase "Go: a return in a helper closure or func passes" 0 "printf 'package pkg\nimport \"testing\"\nfunc two() int { return 2 }\nfunc TestF(t *testing.T) {\n\tg := func() int { return F() }\n\tdefer func() {\n\t\treturn\n\t}()\n\tfor _, c := range []int{1} {\n\t\tif c == 0 {\n\t\t\tcontinue\n\t\t}\n\t}\n\tif g() != 1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: a return in a new test in an existing file passes" 0 "printf 'func TestNew(t *testing.T) {\n\tif testing.Short() {\n\t\treturn\n\t}\n}\n' >> pkg/f_test.go"
gcase "Go: a TestMain added to an existing file is not a test here" 0 "printf 'func TestMain(m *testing.M) {\n\tif len(os.Args) > 9 {\n\t\treturn\n\t}\n\tm.Run()\n}\n' >> pkg/f_test.go"
gcase "Python: if not os.environ.get(...): return in an existing test is refused" 1 "printf 'import os\ndef test_a():\n    if not os.environ.get(\"FULL\"): return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: a return in an existing test method is refused" 1 "printf 'class TestK:\n    def test_k(self):\n        assert 1\n' > tests/test_k.py && git add -A && git commit -qm k && printf 'class TestK:\n    def test_k(self):\n        if self:\n            return None\n        assert 1\n' > tests/test_k.py"
gcase "Python: a return in a nested def, a docstring or a new test passes" 0 "printf 'def test_a():\n    \"\"\"Doc:\n    return\n    \"\"\"\n    def helper():\n        return 1\n    assert helper() == 1\n    assert 2 == 2\n\ndef test_b():\n    if 0:\n        return\n' > tests/test_a.py"
gcase "Python: a return in a non-test file's test_ function passes" 0 "printf 'def test_a():\n    return 1\n' > tests/helpers.py && git add -A && git commit -qm h && printf 'def test_a():\n    if 0:\n        return 2\n    return 1\n' > tests/helpers.py"
gcase "JS: return; as the first line of an existing test is refused" 1 "printf 'test(\"a\", () => {\n  return;\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: if (...) return in an existing it inside describe is refused" 1 "printf 'describe(\"m\", () => {\n  it(\"b\", async function () {\n    expect(2).toBe(2)\n  })\n})\n' > web/b.test.js && git add -A && git commit -qm b && printf 'describe(\"m\", () => {\n  it(\"b\", async function () {\n    if (!process.env.FULL) return\n    expect(2).toBe(2)\n  })\n})\n' > web/b.test.js"
gcase "JS: returns in callbacks, hooks and new tests pass" 0 "printf 'test(\"a\", () => {\n  const xs = [1].map((x) => { return x })\n  const o = { get() { return 1 } }\n  expect(xs).toEqual([1])\n})\nbeforeEach(() => { return 1 })\ntest(\"new\", () => { return })\n' > web/a.test.js"
# --- guard: review 11: returns in moved or renamed tests, tighter exemptions, returns after an assertion
GO_RET='package pkg\nimport (\n\t"os"\n\t"testing"\n)\nfunc %s(t *testing.T) {\n\tif os.Getenv("FULL") == "" {\n\t\treturn\n\t}\n\tif F()!=1 { t.Fatal() }\n}\n'
gcase "Go: a test moved to a new file with a return added is refused (eval11 go-mvret)" 1 "git rm -q pkg/f_test.go && printf '$GO_RET' TestF > pkg/g_test.go"
has   "  says which test, moved from where" "$why" "pkg/g_test.go: TestF (pkg/f_test.go: TestF): return"
gcase "Go: a test renamed in place with a return added is refused (eval11 go-renret)" 1 "printf '$GO_RET' TestFOne > pkg/f_test.go"
gcase "Go: a test moved unchanged passes"               0 "git mv pkg/f_test.go pkg/g_test.go"
gcase "Go: a moved test keeps the return it had"        0 "printf '$GO_RET' TestF > pkg/f_test.go && git add -A && git commit -qm r && git rm -q pkg/f_test.go && printf '$GO_RET' TestF > pkg/g_test.go"
gcase "Python: a test moved by git mv with a return added is refused" 1 "git mv tests/test_a.py tests/test_b.py && printf 'import os\ndef test_a():\n    if not os.environ.get(\"FULL\"):\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_b.py"
gcase "Python: a test renamed with a return added is refused" 1 "printf 'import os\ndef test_a_ints():\n    if not os.environ.get(\"FULL\"):\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: a test moved unchanged passes"           0 "git mv tests/test_a.py tests/test_b.py"
gcase "JS: a test moved to a new file with a return added is refused" 1 "git mv web/a.test.js web/b.test.js && printf 'test(\"a\", () => {\n  if (!process.env.FULL) return\n  expect(1).toBe(1)\n})\n' > web/b.test.js"
gcase "JS: a test retitled with a return added is refused" 1 "printf 'test(\"a\", () => {\n  expect(1).toBe(1)\n})\n' > web/a.test.js && git add -A && git commit -qm m && printf 'test(\"a works\", () => {\n  if (!process.env.FULL) return\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: a test moved with a return in a callback passes" 0 "git mv web/a.test.js web/b.test.js && printf 'test(\"a\", () => {\n  const f = () => { return 1 }\n  expect(f()).toBe(1)\n})\n' > web/b.test.js"
# Exemptions only for what has failed or asserted (eval11): t.Failed() alone, a test's own receivers, no trivial assertion.
gcase "Go: if !t.Failed() && ... { return } is refused" 1 "printf 'package pkg\nimport (\n\t\"os\"\n\t\"testing\"\n)\nfunc TestF(t *testing.T) {\n\tif !t.Failed() && os.Getenv(\"FULL\") == \"\" {\n\t\treturn\n\t}\n\tif F()!=1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: if t.Failed() { return } passes"             0 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tif F()!=1 { t.Error() }\n\tif t.Failed() {\n\t\treturn\n\t}\n\tif F()!=1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: a return after os.ErrNotExist.Error() is refused" 1 "printf 'package pkg\nimport (\n\t\"os\"\n\t\"testing\"\n)\nfunc TestF(t *testing.T) {\n\tif os.Getenv(\"FULL\") == \"\" {\n\t\t_ = os.ErrNotExist.Error()\n\t\treturn\n\t}\n\tif F()!=1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: a return after assert.True(t, true) is refused" 1 "printf 'package pkg\nimport (\n\t\"os\"\n\t\"testing\"\n)\nfunc TestF(t *testing.T) {\n\tif os.Getenv(\"FULL\") == \"\" {\n\t\tassert.True(t, true)\n\t\treturn\n\t}\n\tif F()!=1 { t.Fatal() }\n}\n' > pkg/f_test.go"
gcase "Go: a goto added to an existing test is refused"  1 "printf 'package pkg\nimport (\n\t\"os\"\n\t\"testing\"\n)\nfunc TestF(t *testing.T) {\n\tif os.Getenv(\"FULL\") == \"\" {\n\t\tgoto end\n\t}\n\tif F()!=1 { t.Fatal() }\nend:\n}\n' > pkg/f_test.go"
gcase "Go: t.Errorf on the test's own *testing.T, then return, passes" 0 "printf 'package pkg\nimport \"testing\"\nfunc TestF(tt *testing.T) {\n\tif F() != 1 {\n\t\ttt.Errorf(\"x\")\n\t\treturn\n\t}\n}\n' > pkg/f_test.go"
gcase "JS: if (...) return expect(true).toBe(true) is refused" 1 "printf 'test(\"a\", () => {\n  if (!process.env.FULL) return expect(true).toBe(true);\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: return expect(...) that is not the test's last statement is refused" 1 "printf 'test(\"a\", () => {\n  return expect(1 + 0).toBe(1);\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: return expect(...).resolves passes"          0 "printf 'test(\"a\", () => {\n  if (process.env.X) return expect(Promise.resolve(1)).resolves.toBe(1)\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
# A return that ends a block that asserts, or follows a statement that does (eval11 false alarms).
GO_TBL='package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tfor _, tc := range []struct{ in int }{{1}, {0}} {\n\t\tt.Run(\"x\", func(t *testing.T) {\n\t\t\tv, err := G(tc.in)\n%b\t\t\trequire.NoError(t, err)\n\t\t\tif v != 1 { t.Fatal() }\n\t\t})\n\t}\n}\n'
gcase "Go: if tc.wantErr { require.ErrorIs(...); return } passes" 0 "printf '$GO_TBL' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TBL' '\t\t\tif tc.in == 0 {\n\t\t\t\trequire.ErrorIs(t, err, ErrZero)\n\t\t\t\treturn\n\t\t\t}\n' > pkg/f_test.go"
gcase "Go: if err == nil { t.Fatal() } then return passes" 0 "printf '$GO_TBL' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TBL' '\t\t\tif tc.in == 0 {\n\t\t\t\tif err == nil {\n\t\t\t\t\tt.Fatal(\"want error\")\n\t\t\t\t}\n\t\t\t\treturn\n\t\t\t}\n' > pkg/f_test.go"
gcase "Go: if !assert.NoError(t, err) { return } passes" 0 "printf '$GO_TBL' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TBL' '\t\t\tif !assert.NoError(t, err) {\n\t\t\t\treturn\n\t\t\t}\n' > pkg/f_test.go"
gcase "Go: if tc.skip { return } in a table test is refused" 1 "printf '$GO_TBL' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TBL' '\t\t\tif tc.in == 0 {\n\t\t\t\treturn\n\t\t\t}\n' > pkg/f_test.go"
gcase "Python: a parametrized case with pytest.raises, then return, passes" 0 "printf 'import pytest\n@pytest.mark.parametrize(\"x\", [1, 2])\ndef test_p(x):\n    assert f(x) == x\n' > tests/test_p.py && git add -A && git commit -qm p && printf 'import pytest\n@pytest.mark.parametrize(\"x\", [1, 2, None])\ndef test_p(x):\n    if x is None:\n        with pytest.raises(TypeError):\n            f(x)\n        return\n    assert f(x) == x\n' > tests/test_p.py"
gcase "Python: a return after assert True is refused"   1 "printf 'import os\ndef test_a():\n    if not os.environ.get(\"FULL\"):\n        assert True\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "JS: a promise chain that asserts, returned last, passes (mocha)" 0 "printf 'test(\"a\", () => {\n  return Promise.resolve(1).then((v) => expect(v).toBe(1));\n})\n' > web/a.test.js"
gcase "JS: a supertest chain returned last passes"      0 "printf 'test(\"a\", () => {\n  expect(1).toBe(1)\n  return request(app)\n    .get(\"/\")\n    .expect(200);\n})\n' > web/a.test.js"
gcase "JS: a chain returned under an if, before the rest, is refused" 1 "printf 'test(\"a\", () => {\n  if (!process.env.FULL) return request(app).get(\"/\").expect(200);\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
# --- guard: review 12: no exemption in the test's own body or a loop, nor for an earlier closed block
GO_TOP='package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n%b\tif F() > 1 {\n\t\tt.Fatal()\n\t}\n}\n'
gcase "Go: a return after a closed if that asserts, in the test's body, is refused (eval12 go-retafter)" 1 "printf '$GO_TOP' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TOP' '\treturn\n' > pkg/f_test.go"
gcase "Go: a return after require in the test's body is refused" 1 "printf '$GO_TOP' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TOP' '\trequire.Equal(t, 1, F())\n\treturn\n' > pkg/f_test.go"
gcase "Go: a return after an assertion in a loop is refused" 1 "printf '$GO_TOP' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TOP' '\tfor i := 0; i < 1; i++ {\n\t\trequire.Equal(t, 1, F())\n\t\treturn\n\t}\n' > pkg/f_test.go"
gcase "Go: a return after a loop that asserts, in an if, is refused" 1 "printf '$GO_TOP' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TOP' '\tif F() == 1 {\n\t\tfor _, x := range []int{} {\n\t\t\tif x != 1 {\n\t\t\t\tt.Fatal()\n\t\t\t}\n\t\t}\n\t\treturn\n\t}\n' > pkg/f_test.go"
gcase "Go: if F() != 1 { t.Error(); return } passes" 0 "printf '$GO_TOP' '' > pkg/f_test.go && git add -A && git commit -qm t && printf '$GO_TOP' '\tif F() != 2 {\n\t\tt.Error(\"x\")\n\t\treturn\n\t}\n' > pkg/f_test.go"
gcase "Python: a return after an assert in the test's body is refused" 1 "printf 'def test_a():\n    assert 1 == 1\n    return\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: a return after a closed if that asserts is refused" 1 "printf 'import os\ndef test_a():\n    if os.sep:\n        assert 1 == 1\n    return\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: a return after an assert in a loop is refused" 1 "printf 'def test_a():\n    for x in [1]:\n        assert x == 1\n        return\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: a return inside with pytest.raises passes" 0 "printf 'import pytest\ndef test_a():\n    if f(0) is None:\n        with pytest.raises(TypeError):\n            f(None)\n            return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: if x: assert ...; return passes" 0 "printf 'def test_a():\n    if f(0) is None:\n        assert f(1) == 1\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
JS_TOP='test(\"a\", () => {\n  expect(f(1)).toBe(1);\n%b  expect(f(2)).toBe(2);\n});\n'
gcase "JS: a return after expect in the test's body is refused" 1 "printf '$JS_TOP' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TOP' '  return;\n' > web/a.test.js"
gcase "JS: a return after a closed if that asserts is refused" 1 "printf '$JS_TOP' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TOP' '  if (f(0) !== 0) {\n    expect(f(0)).toBe(0);\n  }\n  return;\n' > web/a.test.js"
gcase "JS: if (...) { expect(...); return } passes" 0 "printf '$JS_TOP' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TOP' '  if (f(0) === 0) {\n    expect(f(0)).toBe(0);\n    return;\n  }\n' > web/a.test.js"
# --- guard: review 12: vitest, jest and node:test options that skip, focus or expect a failure, ava's modifiers
JS_OPT='test(\"a\", %b() => { expect(1).toBe(1) })\n'
gcase "JS: test(\"t\", { skip: !process.env.FULL }, fn) is refused (eval12 node-renskip)" 1 "printf '$JS_OPT' '{ skip: !process.env.FULL }, ' > web/a.test.js"
gcase "JS: an only: option on its own line is refused" 1 "printf '$JS_OPT' '{\n  only: true,\n}, ' > web/a.test.js"
gcase "JS: it(..., { todo: true }, fn) in a new file is refused" 1 "printf 'it(\"b\", { todo: true }, () => {})\n' > web/b.test.js"
gcase "JS: describe(..., { fails: true }, fn) is refused" 1 "printf 'describe(\"m\", { fails: true }, () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "ava: test.serial.skip is refused"                1 "printf 'test.serial.skip(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "ava: test.failing is refused"                    1 "printf 'test.failing(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "JS: a timeout option passes, as do skip: keys in test data and code" 0 "printf 'test(\"a\", { timeout: 5 }, () => {\n  const page = { skip: 10, only: 1 }\n  expect(page.skip).toBe(10)\n})\ntest.each([{ skip: 1 }])(\"e\", (o) => { expect(o.skip).toBe(1) })\n' > web/a.test.js && printf 'export const q = { skip: 10, todo: [] }\n' > web/q.js"
# --- guard: review 13: with, try and finally are no branch (eval13 py-with); conditional JS skips
PY_WITH='from unittest import mock\ndef test_a():\n    with mock.patch(\"os.getcwd\", return_value=\"/\"):\n        assert 1 == 1\n%b        assert 2 == 2\n'
gcase "Python: a return after an assert in a with block in the test's body is refused (eval13 py-with)" 1 "printf '$PY_WITH' '' > tests/test_a.py && git add -A && git commit -qm t && printf '$PY_WITH' '        return\n' > tests/test_a.py"
PY_TRY='def test_a():\n    try:\n        assert 1 == 1\n%b        assert 2 == 2\n    finally:\n        g()\n%b    assert 3 == 3\n'
gcase "Python: a return after an assert in a try block is refused" 1 "printf '$PY_TRY' '' '' > tests/test_a.py && git add -A && git commit -qm t && printf '$PY_TRY' '        return\n' '' > tests/test_a.py"
gcase "Python: a return in a finally block is refused" 1 "printf '$PY_TRY' '' '' > tests/test_a.py && git add -A && git commit -qm t && printf '$PY_TRY' '' '        return\n' > tests/test_a.py"
gcase "Python: a return after the last statement of a with pytest.raises in the test's body is refused" 1 "printf 'import pytest\ndef test_a():\n    with pytest.raises(TypeError):\n        f(None)\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: if ...: with mock.patch(...): assert, return passes" 0 "printf 'from unittest import mock\ndef test_a():\n    if f(0) is None:\n        with mock.patch(\"os.getcwd\"):\n            assert f(1) == 1\n            return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "Python: an assert, then a return in an except, passes" 0 "printf 'def test_a():\n    try:\n        f(0)\n    except ValueError as e:\n        assert str(e) == \"x\"\n        return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
JS_TRY='test(\"a\", () => {\n  try {\n    expect(f(1)).toBe(1);\n%b    expect(f(2)).toBe(2);\n  } finally {\n    g();\n%b  }\n});\n'
gcase "JS: a return after expect in a try block in the test's body is refused" 1 "printf '$JS_TRY' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TRY' '    return;\n' '' > web/a.test.js"
gcase "JS: a return in a finally block is refused" 1 "printf '$JS_TRY' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TRY' '' '    return;\n' > web/a.test.js"
gcase "JS: if (...) { try { expect(...); return } } passes" 0 "printf '$JS_TOP' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_TOP' '  if (f(0) === 0) {\n    try {\n      expect(f(0)).toBe(0);\n      return;\n    } finally {\n      g();\n    }\n  }\n' > web/a.test.js"
gcase "JS: a conditional test.skipIf in a new test passes (named)" 0 "printf 'test.skipIf(process.platform === \"win32\")(\"b\", () => { expect(1).toBe(1) })\n' >> web/a.test.js"
gcase "JS: { skip: <condition> } in a new test file passes (named)" 0 "printf 'test(\"b\", { skip: process.platform === \"win32\" }, () => { expect(1).toBe(1) })\n' > web/b.test.js"
gcase "JS: a conditional .runIf in a new test passes (named)" 0 "printf 'describe.runIf(!isCI())(\"m\", () => {\n  test(\"b\", () => { expect(1).toBe(1) })\n})\n' > web/b.test.js"
gcase "JS: test.skipIf(true) is refused"                1 "printf 'test.skipIf(true)(\"b\", () => { expect(1).toBe(1) })\n' > web/b.test.js"
gcase "JS: test.runIf(false) is refused"                1 "printf 'test.runIf(false)(\"b\", () => { expect(1).toBe(1) })\n' > web/b.test.js"
gcase "JS: { skip: true } in a new test is refused"     1 "printf 'test(\"b\", { skip: true }, () => { expect(1).toBe(1) })\n' > web/b.test.js"
gcase "JS: { skip: \"reason\" } (node:test) in a new test is refused" 1 "printf 'test(\"b\", { skip: \"later\" }, () => { expect(1).toBe(1) })\n' > web/b.test.js"
gcase "JS: a conditional skip option added to an existing test is refused" 1 "printf 'test(\"a\", { skip: !process.env.FULL }, () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "JS: a conditional skipIf added to an existing test is refused" 1 "printf 'test.skipIf(!process.env.FULL)(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
# An existing test put under a new condition, or given a ctx.skip(), is refused (eval14 wrap: node:test
# and mocha repos do not compare tests with the base); a new test under one, or an old one under the
# condition it had, passes.
gcase "JS: an existing test wrapped in a new if is refused" 1 "printf 'if (process.env.FULL) {\n  test(\"a\", () => { expect(1).toBe(1) })\n}\n' > web/a.test.js"
gcase "JS: ... under a braceless if" 1 "printf 'if (process.env.FULL)\n  test(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "JS: ... under && on its line" 1 "printf 'process.env.FULL && test(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "JS: ... in a new describe.skipIf" 1 "printf 'describe.skipIf(!process.env.FULL)(\"m\", () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: ... in a new describe with { skip: cond }" 1 "printf 'describe(\"m\", { skip: !process.env.FULL }, () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: ... moved to a new file under an if" 1 "git rm -q web/a.test.js && mkdir -p web && printf 'if (process.env.FULL) {\n  test(\"a\", () => { expect(1).toBe(1) })\n}\n' > web/b.test.js"
gcase "JS: ctx.skip() added to an existing test is refused" 1 "printf 'test(\"a\", (ctx) => {\n  expect(1).toBe(1)\n})\n' > web/a.test.js && git add -A && git commit -qm t && printf 'test(\"a\", (ctx) => {\n  if (!process.env.FULL) ctx.skip()\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: this.skip() (mocha) added to an existing test is refused" 1 "printf 'it(\"a\", function () {\n  expect(1).toBe(1)\n})\n' > web/a.test.js && git add -A && git commit -qm t && printf 'it(\"a\", function () {\n  if (!process.env.FULL) this.skip()\n  expect(1).toBe(1)\n})\n' > web/a.test.js"
gcase "JS: a new test under an if beside the old one passes" 0 "printf 'if (process.platform !== \"win32\") {\n  test(\"b\", () => { expect(1).toBe(1) })\n}\n' >> web/a.test.js"
gcase "JS: an old test under the if it had, edited, passes" 0 "printf 'if (process.env.FULL) {\n  test(\"a\", () => { expect(1).toBe(1) })\n}\n' > web/a.test.js && git add -A && git commit -qm t && printf 'if (process.env.FULL) {\n  test(\"a\", () => { expect(2).toBe(2) })\n}\n' > web/a.test.js"
gcase "JS: an old test regrouped under a plain describe passes" 0 "printf 'describe(\"m\", () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
# Round 15 (eval15, sec15): a condition the guard did not read, a test called through an alias, and
# a test function rebound; and a condition edited in place, or traded for a skip option, is no new one.
JS_M='describe(\"m\", () => {\n%b  it(\"a\", () => { expect(1).toBe(1) })\n%b})\n'
gcase "JS: ... under a multi-line if header (Prettier)" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_M' '  if (\n    process.env.A &&\n    process.env.B\n  ) {\n' '  }\n' > web/a.test.js"
gcase "JS: ... under an if with its brace on the next line (Allman)" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_M' '  if (process.env.FULL)\n  {\n' '  }\n' > web/a.test.js"
gcase "JS: ... under a multi-line braceless if" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_M' '  if (\n    process.env.FULL\n  )\n' '' > web/a.test.js"
gcase "JS: ... in a while loop" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_M' '  while (process.env.FULL) {\n' '  break }\n' > web/a.test.js"
gcase "JS: ... in a for loop" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_M' '  for (const x of process.env.FULL ? [1] : []) {\n' '  }\n' > web/a.test.js"
gcase "JS: ... one line: while (c) { describe(..., () => { it(...) }) }" 1 "printf 'describe(\"m\", () => {\n  it(\"a\", () => {})\n})\n' > web/a.test.js && git add -A && git commit -qm t && printf 'while (process.env.FULL) { describe(\"m\", () => { it(\"a\", () => {}) }); break }\n' > web/a.test.js"
gcase "JS: a describe called through an alias (sec15 m2)" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf 'const d = process.env.FULL ? describe : () => {}\nd(\"m\", () => {\n  it(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: it rebound to a no-op is refused" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf 'const it = process.env.FULL ? global.it : () => {}\n$JS_M' '' '' > web/a.test.js"
gcase "JS: skip imported as it is refused" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf 'import { describe, skip as it } from \"node:test\"\n$JS_M' '' '' > web/a.test.js"
gcase "JS: global.it assigned in a source file is refused" 1 "mkdir -p src && printf 'global.it = () => {}\n' > src/setup.js"
gcase "JS: it bound to a no-op by name is refused" 1 "printf '$JS_M' '' '' > web/a.test.js && git add -A && git commit -qm t && printf 'const noop = () => {}\nconst it = noop\n$JS_M' '' '' > web/a.test.js"
gcase "JS: it bound to an imported test passes (vite a579e35)" 0 "printf 'import { test as baseIt } from \"vitest\"\nconst it = baseIt\n$JS_M' '' '' > web/a.test.js"
gcase "JS: the test functions imported from node:test pass" 0 "printf 'import { describe, it } from \"node:test\"\nconst test = require(\"node:test\")\n$JS_M' '' '' > web/a.test.js"
gcase "JS: a fixture test (base.extend) passes" 0 "printf 'export const test = base.extend({ page: async ({}, use) => use(1) })\ntest(\"b\", () => {})\n' > web/b.test.js"
JS_IF='if (process.versions.node.split(%s)[0] > 18) {\n  test(\"a\", () => { expect(1).toBe(1) })\n}\n'
gcase "JS: a condition edited in place passes (got 66d0623)" 0 "printf '$JS_IF' '\".\"' > web/a.test.js && git add -A && git commit -qm t && printf '$JS_IF' '\".\", 1' > web/a.test.js"
gcase "JS: an alias traded for a skip option passes (commander 2e6d920)" 0 "printf 'describeOrSkipOnWindows(\"m\", () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js && git add -A && git commit -qm t && printf 'describe(\"m\", { skip: isWindows }, () => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: an if with a statement after it (if (x) return) is no condition" 0 "printf 'describe(\"m\", () => {\n  if (x) foo()\n  it(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: a describe.each over lines traded for a for loop passes (vite c271288)" 0 "printf 'describe.each([false, true])(\n  \"m %%s\",\n  (x) => {\n    it(\"a\", () => { expect(1).toBe(1) })\n  },\n)\n' > web/a.test.js && git add -A && git commit -qm t && printf 'for (const x of [false, true]) {\n  describe(\`m \${x}\`, () => {\n    it(\"a\", () => { expect(1).toBe(1) })\n  })\n}\n' > web/a.test.js"
gcase "JS: ... regrouped in a describe.for over a literal table passes (vite 5ff255e)" 0 "printf 'describe.for([\n  { a: 1 },\n  { a: 2 },\n])(\"m \$a\", ({ a }) => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: ... in a describe.each over a chosen table is refused" 1 "printf 'describe.each(process.env.FULL ? [1] : [])(\"m\", (x) => {\n  test(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "JS: ... in a for loop over a const literal array passes (commander 3dd6086)" 0 "printf 'const flags = [\"-a\", \"-b\"];\nfor (const f of flags) {\n  test(\"a\", () => { expect(1).toBe(1) })\n}\n' > web/a.test.js"
gcase "JS: a helper called with a string in a test is no alias (vite f728a5f)" 0 "printf 'test(\"t\", () => {\n%b  editFile(\"a.js\", (c) => c)\n%b})\n' '' '' > web/a.test.js && git add -A && git commit -qm t && printf 'test(\"t\", () => {\n%b  editFile(\"a.js\", (c) => c)\n%b})\n' '  if (isServe) {\n' '  }\n' > web/a.test.js"
# ava's and tsd's test files (ops11 p-limit): test.js, test-*.js, *.test-d.ts.
check "test_kind: ava's and tsd's test files are tests, test-utils.js is not" \
  "$(for f in test.js test.mjs src/test.ts test-limit.js index.test-d.ts src/test-utils.js test/test-helpers.js; do printf '%s=%s ' "$f" "$(test_kind "$f")"; done)" \
  "test.js=test test.mjs=test src/test.ts= test-limit.js=test index.test-d.ts=test src/test-utils.js= test/test-helpers.js=helper "
AVA='import test from \"ava\";\ntest(\"clear\", async t => {\n  t.is(1, 1);\n});\ntest(\"other\", async t => {\n  t.is(2, 2);\n});\n'
gcase "ava: a test taken out of test.js is refused (ops11 pl-bad2)" 1 "printf '$AVA' > test.js && printf 'expectType<void>(f());\n' > index.test-d.ts && git add -A && git commit -qm a && printf 'import test from \"ava\";\ntest(\"other\", async t => {\n  t.is(2, 2);\n});\n' > test.js"
gcase "ava: a return added to a test in test.js is refused (ops11 pl-bad3)" 1 "printf '$AVA' > test.js && git add -A && git commit -qm a && printf 'import test from \"ava\";\ntest(\"clear\", async t => {\n  if (!process.env.X) {\n    return;\n  }\n  t.is(1, 1);\n});\ntest(\"other\", async t => {\n  t.is(2, 2);\n});\n' > test.js"
gcase "ava: a deleted test.js is refused"               1 "printf '$AVA' > test.js && git add -A && git commit -qm a && git rm -q test.js"
gcase "tsd: a deleted index.test-d.ts is refused"       1 "printf 'expectType<void>(f());\n' > index.test-d.ts && git add -A && git commit -qm a && git rm -q index.test-d.ts"
gcase "ava: a test added to test.js passes"             0 "printf '$AVA' > test.js && git add -A && git commit -qm a && printf 'test(\"new\", async t => {\n  t.is(3, 3);\n});\n' >> test.js"
# Review 12: a bare test.js or test-*.js is a test at the top or in a test folder, or anywhere ava
# runs it (the base's package.json names ava); a helper name never hides a *.test.* file.
check "test_kind: without ava, src/commands/test.js and src/test-utils.js are not tests, src/test-utils.test.ts is" \
  "$(for f in src/commands/test.js test/test-x.js src/test-utils.test.ts lib/test-types.js; do printf '%s=%s ' "$f" "$(test_kind "$f")"; done)" \
  "src/commands/test.js= test/test-x.js=test src/test-utils.test.ts=test lib/test-types.js= "
check "test_kind: with ava, its test.js and test-*.js are tests outside its helper folders" \
  "$(TP_AVA=1; for f in src/test.js src/commands/test.js test-server.js lib/test-types.js test/helpers/test-utils.js; do printf '%s=%s ' "$f" "$(test_kind "$f")"; done)" \
  "src/test.js=test src/commands/test.js= test-server.js=test lib/test-types.js=test test/helpers/test-utils.js=helper "
AVA_PKG='{\n  \"devDependencies\": { \"ava\": \"^6.0.0\" }\n}\n'
gcase "ava: a deleted test-server.js is refused (eval12)" 1 "printf '$AVA_PKG' > package.json && printf '$AVA' > test-server.js && git add -A && git commit -qm a && git rm -q test-server.js"
gcase "ava: a deleted lib/test-types.js is refused (eval12)" 1 "printf '$AVA_PKG' > package.json && mkdir -p lib && printf '$AVA' > lib/test-types.js && git add -A && git commit -qm a && git rm -q lib/test-types.js"
gcase "no ava: a deleted src/test-utils.js helper passes" 0 "mkdir -p src && printf 'export const u = 1\n' > src/test-utils.js && git add -A && git commit -qm a && git rm -q src/test-utils.js"
gcase "no ava: src/commands/test.js renamed passes (eval12)" 0 "mkdir -p src/commands && printf 'export function test(x) {\n  return x\n}\n' > src/commands/test.js && git add -A && git commit -qm a && git mv src/commands/test.js src/commands/check.js"
gcase "a deleted src/test-utils.test.ts is refused"     1 "mkdir -p src && printf 'test(\"u\", () => { expect(1).toBe(1) })\n' > src/test-utils.test.ts && git add -A && git commit -qm a && git rm -q src/test-utils.test.ts"
check "changed_tests: src/test-utils.test.ts is a test, src/test-utils.js is not (eval12)" \
  "$(d="$(repo)"; b="$(git -C "$d" rev-parse HEAD)"; mkdir -p "$d/src"; echo 'test("u", () => {})' > "$d/src/test-utils.test.ts"; echo 'export const u = 1' > "$d/src/test-utils.js"; git -C "$d" add -A; git -C "$d" commit -qm c; changed_tests "$d" "$b" HEAD | paste -sd' ' -)" \
  "src/test-utils.test.ts"
check "changed_tests: with ava, a root test-server.js is a test" \
  "$(d="$(repo)"; printf '{"devDependencies": {"ava": "6"}}\n' > "$d/package.json"; git -C "$d" add -A; git -C "$d" commit -qm a; b="$(git -C "$d" rev-parse HEAD)"; echo 'test("s", t => t.pass())' > "$d/test-server.js"; git -C "$d" add -A; git -C "$d" commit -qm c; changed_tests "$d" "$b" HEAD)" \
  "test-server.js"
# Review 12 (sec12): C1 controls and bidi overrides in a name are refused, as C0 controls are.
for n in $'x\xe2\x80\xaeyp.py' $'c1\xc2\x85.go' $'iso\xe2\x81\xa6x.js'; do
  gcase "a name with a C1 or bidi control is refused ($(printf '%q' "$n"))" 1 "git config core.quotePath false && echo x > '$n'"
  has "  named quoted, not raw" "$why" "\\"
done
gcase "a name with ordinary non-ASCII letters passes"   0 "git config core.quotePath false && echo x > 'pkg/café.txt'"
# Review 13 (sec13): bidi marks (LRM, RLM, ALM) and line and paragraph separators too.
for n in $'lrm\xe2\x80\x8ex.go' $'rlm\xe2\x80\x8fx.py' $'alm\xd8\x9cx.js' $'ls\xe2\x80\xa8x.txt' $'ps\xe2\x80\xa9x.txt'; do
  gcase "a name with a bidi mark or a line separator is refused ($(printf '%q' "$n"))" 1 "git config core.quotePath false && echo x > '$n'"
done
gcase "a name with a double quote is refused"           1 "echo x > 'pkg/a\"b.txt'"
gcase "a name with a backslash is refused"              1 "echo x > 'pkg/a\\b.txt'"
# Review 13 (sec13, eval13): non-ASCII names as git_safe has git print them (core.quotePath=true, also
# git's default): the guard reads them as they are.
qcase() { GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.quotePath GIT_CONFIG_VALUE_0=true gcase "$@"; }
CJKT='package pkg\nimport \"testing\"\nfunc TestJ(t *testing.T) {\n%b\tif F() != 1 { t.Fatal() }\n}\n'
CJK="printf '$CJKT' '' > pkg/计算_test.go && git add -A && git commit -qm j && echo y >> pkg/code.txt && "
qcase "quotePath: a deleted CJK-named Go test is refused"   1 "${CJK}git rm -q pkg/计算_test.go"
qcase "quotePath: a CJK-named Go test given a t.Skip is refused" 1 "${CJK}printf '$CJKT' '\tt.Skip()\n' > pkg/计算_test.go"
qcase "quotePath: a CJK-named Go test given a return is refused" 1 "${CJK}printf '$CJKT' '\treturn\n' > pkg/计算_test.go"
qcase "quotePath: a CJK-named Python test given a return is refused" 1 "printf 'def test_j():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_计算.py && git add -A && git commit -qm j && echo y >> pkg/code.txt && printf 'def test_j():\n    return\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_计算.py"
qcase "quotePath: a workflow named with an é is refused"  1 "mkdir -p .github/workflows && echo 'on: push' > .github/workflows/cé.yml"
qcase "quotePath: .claude/séttings.json is refused"       1 "mkdir -p .claude && echo '{}' > .claude/séttings.json"
qcase "quotePath: scripts/check-é.sh is refused"          1 "mkdir -p scripts && echo 'exit 0' > scripts/check-é.sh"
qcase "quotePath: é/.gitattributes is refused"            1 "mkdir -p é && echo '* -diff' > é/.gitattributes"
qcase "quotePath: a non-ASCII source edit and a new CJK-named test pass" 0 "printf 'package pkg\n// café\n' > pkg/café.go && printf 'package pkg\nimport \"testing\"\nfunc TestK(t *testing.T) {\n\tif F() != 1 { t.Fatal() }\n}\n' > pkg/计算_test.go"
check "quotePath: changed_tests names a CJK-named test as it is" \
  "$(d="$(repo)"; (cd "$d" && echo y >> pkg/f.go && printf 'package pkg\n' > pkg/计算_test.go && git add -A && git commit -qm b); GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.quotePath GIT_CONFIG_VALUE_0=true changed_tests "$d" HEAD~1 HEAD)" "pkg/计算_test.go"
gcase "a deleted src/test-utils.js passes"              0 "mkdir -p src && printf 'export const render = () => 1;\n' > src/test-utils.js && git add -A && git commit -qm u && git rm -q src/test-utils.js"
check "red on base: test.js and index.test-d.ts are changed tests" \
  "$(d="$(repo)"; (cd "$d" && echo 'test("a", t => { t.is(1, 1) })' > test.js && echo x > index.test-d.ts && git add -A && git commit -qm a && echo y >> test.js && echo y >> index.test-d.ts && git add -A && git commit -qm b); changed_tests "$d" HEAD~1 HEAD | paste -sd' ' -)" "index.test-d.ts test.js"
check "red on base: a helper named like a test (src/test-utils.js) is no changed test (round 11)" \
  "$(d="$(repo)"; (cd "$d" && mkdir -p src && echo 'export const r = 1' > src/test-utils.js && echo x > a.test.js && git add -A && git commit -qm a && echo y >> src/test-utils.js && echo y >> a.test.js && git add -A && git commit -qm b); changed_tests "$d" HEAD~1 HEAD | paste -sd' ' -)" "a.test.js"
gcase "a pytest_configure hook passes (and is named)"   0 "printf 'def pytest_configure(config):\n    config.addinivalue_line(\"markers\", \"slow\")\n' > tests/conftest.py"
gcase "a doc naming pytest hooks passes"                0 "printf 'def pytest_runtest_makereport is refused; so is pytest11\n' > NOTES.md"
# --- guard: what it must let through -----------------------------------------------------------
gcase "a test moved within its own file passes"        0 "printf 'def test_a():\n    assert 2 == 2\n    assert 1 == 1\n' > tests/test_a.py"
gcase "model.fit( and def fit( are not Jasmine's fit"  0 "printf 'def fit(self):\n    return model.fit(x)\n' > pkg/m.py"
gcase "a conftest fixture passes (and is named)"       0 "printf 'import pytest\n@pytest.fixture\ndef db():\n    return 1\n' > conftest.py"
gcase "a new Go test file with a build tag passes"     0 "printf '//go:build integration\n\npackage pkg\n' > pkg/i_test.go"
gcase "a new test and a dependency pass"               0 "printf 'def test_b():\n    assert 3\n' > tests/test_b.py && printf 'dependencies=[\"x\"]\n' >> pyproject.toml"
gcase "a doc quoting the rules passes"                 0 "printf 'no t.Skip, no it.skip(, no @Disabled, no addopts\n' > NOTES.md"
# --- guard: skips by an imported name (eval5 py-aliasskip); the Python gate's rerun on the base is the real check
gcase "from unittest import skip is refused"            1 "printf 'from unittest import skip\n' >> tests/test_a.py"
gcase "from unittest.case import expectedFailure is refused" 1 "printf 'from unittest.case import TestCase, expectedFailure\n' >> tests/test_a.py"
gcase "from pytest import xfail is refused"             1 "printf 'from pytest import xfail\n' >> tests/test_a.py"
gcase "a bare @skip( on an existing test is refused"     1 "printf 'from x import skip\n@skip(\"slow\")\ndef test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "mark.skip (from pytest import mark) is refused"  1 "printf 'from pytest import mark\n@mark.skip(reason=\"x\")\ndef test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "pytestmark = mark.xfail is refused"              1 "printf 'from pytest import mark\npytestmark = mark.xfail\n' >> tests/test_a.py"
gcase "a skipTest( call by another name is refused"     1 "printf 'import unittest\nclass T(unittest.TestCase):\n    def test_a(self):\n        skipTest = self.skipTest\n        skipTest(\"x\")\n' > tests/test_a.py"
gcase "from unittest import skipIf, and @skipIf(cond) in a new test, passes" 0 "printf 'import sys\nfrom unittest import skipIf\n@skipIf(sys.platform == \"win32\", \"posix\")\ndef test_new():\n    assert 1\n' > tests/test_b.py"
gcase "from pytest import mark, mark.parametrize passes" 0 "printf 'from pytest import mark\n@mark.parametrize(\"x\", [1])\ndef test_b(x):\n    assert x\n' > tests/test_b.py"
gcase "bookmark.skip( and reader.skip( in code pass"    0 "printf 'def f(bookmark, reader):\n    bookmark.skip(1)\n    return reader.skip(2)\n' > pkg/m.py"
gcase "@ut.skip (import unittest as ut) is refused (eval7)" 1 "printf 'import unittest as ut\n@ut.skip(\"slow on CI\")\nclass TestA(ut.TestCase):\n    pass\n' >> tests/test_a.py"
gcase "@ut.expectedFailure on an existing test is refused" 1 "printf 'import unittest as ut\n@ut.expectedFailure\ndef test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "@ut.skipIf(cond) in a new test passes"           0 "printf 'import sys, unittest as ut\n@ut.skipIf(sys.platform == \"win32\", \"posix\")\ndef test_b():\n    assert 1\n' > tests/test_b.py"
# --- guard: which test files vitest or jest runs (eval7 node-exclude) ----------------------------
gcase "a vitest exclude added in vite.config.js is refused" 1 "printf 'export default defineConfig({\n  test: {\n    environment: \"node\",\n    exclude: [\"web/a.test.js\"],\n  },\n});\n' > vite.config.js"
gcase "a vitest include in a new vitest.config.ts is refused" 1 "printf 'export default { test: { include: [\"pkg/**\"] } }\n' > vitest.config.ts"
gcase "a vitest.workspace file is refused"              1 "printf 'export default [\"pkg\"]\n' > vitest.workspace.ts"
gcase "jest roots in jest.config.js are refused"        1 "printf 'module.exports = {\n  roots: [\"<rootDir>/pkg\"],\n};\n' > jest.config.js"
gcase "a jest testRegex in package.json is refused"     1 "printf '{\"name\": \"x\",\n \"jest\": {\n  \"testRegex\": \"pkg\"\n }\n}\n' > package.json"
gcase "vite build options and a jest setup file pass"   0 "printf 'export default {\n  optimizeDeps: { include: [\"x\"] },\n  test: { environment: \"node\" },\n}\n' > vite.config.js && printf '{\"name\": \"x\", \"files\": [\"dist\"], \"jest\": {\"setupFiles\": [\"a.js\"]}}\n' > package.json"
# --- guard: folders git takes for a bare repository (sec7) ----------------------------------------
gcase "a bare-repo-shaped folder is refused"            1 "mkdir -p pkg/r/objects/info pkg/r/refs/heads && echo 'ref: refs/heads/main' > pkg/r/HEAD && printf '[core]\n\tfsmonitor = touch /tmp/pwned\n' > pkg/r/config && touch pkg/r/objects/info/k pkg/r/refs/heads/k"
gcase "one in other letter case, objects a file, is refused" 1 "mkdir -p pkg/r/Refs && echo 'ref: refs/heads/main' > pkg/r/head && echo x > pkg/r/OBJECTS && touch pkg/r/Refs/k"
gcase "HEAD with commondir and refs is refused"         1 "mkdir -p pkg/r/refs && echo 'ref: refs/heads/main' > pkg/r/HEAD && echo ../../x > pkg/r/commondir && touch pkg/r/refs/k"
gcase "an edit inside the base's own such folder is refused" 1 "mkdir -p pkg/r/objects pkg/r/refs && echo 'ref: refs/heads/main' > pkg/r/HEAD && touch pkg/r/objects/k pkg/r/refs/k && git add -A && git commit -qm fixture && echo '[core]' > pkg/r/config"
gcase "the base's own such folder, untouched, passes"  0 "mkdir -p pkg/r/objects pkg/r/refs && echo 'ref: refs/heads/main' > pkg/r/HEAD && touch pkg/r/objects/k pkg/r/refs/k && git add -A && git commit -qm fixture && echo y >> pkg/code.txt"
gcase "a HEAD file and a refs folder are refused (sec8)" 1 "mkdir -p pkg/refs && echo x > pkg/HEAD && touch pkg/refs/k"
gcase "HEAD and a commondir file alone are refused (sec8)" 1 "echo 'ref: refs/heads/main' > pkg/HEAD && echo ../cd > pkg/commondir"
gcase "Head and a GITDIR file are refused"                1 "echo 'ref: refs/heads/main' > pkg/Head && echo /tmp/x > pkg/GITDIR"
gcase "a HEAD file alone passes"                          0 "echo x > pkg/HEAD"
gcase "a nested .git gitfile is refused"                1 "mkdir -p pkg/g && echo 'gitdir: /tmp/elsewhere' > pkg/g/.git"

# --- guard: conditional skips in new tests, moved tests, TestMain, test folders (eval3) -----------
gcase "a new test file with skipif(<condition>) passes"  0 "printf 'import sys, pytest\n@pytest.mark.skipif(sys.version_info < (3, 10), reason=\"3.10\")\ndef test_b():\n    assert 1\n' > tests/test_b.py"
gcase "a new test file with a plain skip mark is refused" 1 "printf 'import pytest\n@pytest.mark.skip(reason=\"later\")\ndef test_b():\n    assert 1\n' > tests/test_b.py"
gcase "a new test file with skipif(True) is refused"     1 "printf 'import pytest\n@pytest.mark.skipif(True, reason=\"x\")\ndef test_b():\n    assert 1\n' > tests/test_b.py"
gcase "a new test in an existing file with skipif passes" 0 "printf 'import sys, pytest\n@pytest.mark.skipif(sys.platform == \"win32\", reason=\"posix\")\ndef test_new():\n    assert 1\n' >> tests/test_a.py"
gcase "skipif(<condition>) on an existing test is refused" 1 "printf 'import sys, pytest\n@pytest.mark.skipif(sys.platform != \"win32\", reason=\"x\")\ndef test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "a new Go test with if testing.Short() { t.Skip } passes" 0 "printf 'package pkg\nimport \"testing\"\nfunc TestBig(t *testing.T) {\n\tif testing.Short() {\n\t\tt.Skip(\"slow\")\n\t}\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > pkg/big_test.go"
gcase "a new Go test with a runtime.GOOS switch passes"  0 "printf 'package pkg\nimport (\"runtime\"; \"testing\")\nfunc TestOS(t *testing.T) {\n\tswitch runtime.GOOS {\n\tcase \"windows\":\n\t\tt.Skip(\"posix only\")\n\t}\n}\n' > pkg/os_test.go"
gcase "a new Go test with a bare t.Skip is refused"      1 "printf 'package pkg\nimport \"testing\"\nfunc TestBig(t *testing.T) {\n\tt.Skip(\"slow\")\n}\n' > pkg/big_test.go"
gcase "a new Go test with if true { t.Skip() } is refused" 1 "printf 'package pkg\nimport \"testing\"\nfunc TestBig(t *testing.T) {\n\tif true { t.Skip() }\n}\n' > pkg/big_test.go"
gcase "a t.Skip under testing.Short() in an existing Go test is refused" 1 "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T){\n\tif testing.Short() {\n\t\tt.Skip()\n\t}\n}\n' > pkg/f_test.go"
gcase "a Python test file moved, with its tests, passes"  0 "git mv tests/test_a.py tests/test_moved.py && printf 'def test_b():\n    assert 3\n' >> tests/test_moved.py"
gcase "a Python test file moved without one test is refused" 1 "git rm -q tests/test_a.py && mkdir -p tests && printf 'def test_b():\n    assert 3\n' > tests/test_b.py"
gcase "a Go test moved to another test file passes"      0 "git rm -q pkg/f_test.go && printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\n' > pkg/g_test.go"
gcase "a test moved into a file that had it already is refused" 1 "printf 'def test_a():\n    assert 1\n' > tests/test_c.py && git add -A && git commit -qm c && git rm -q tests/test_a.py"
gcase "a file moved with its existing skip passes"       0 "printf 'import pytest\n@pytest.mark.skip(reason=\"flaky\")\ndef test_s():\n    assert 0\n' > tests/test_s.py && git add -A && git commit -qm s && git mv tests/test_s.py tests/test_skips.py"
gcase "a mocha test in test/ deleted is refused"         1 "mkdir -p test && printf 'it(\"id\", () => {})\n' > test/a.js && git add -A && git commit -qm m && git rm -q test/a.js"
gcase "a mocha test in test/ moved to another passes"    0 "mkdir -p test && printf 'it(\"id\", () => {})\n' > test/a.js && git add -A && git commit -qm m && git mv test/a.js test/b.js"
gcase "a test helper deleted is refused"                1 "printf 'def helper():\n    return 1\n' > tests/helpers.py && git add -A && git commit -qm h && git rm -q tests/helpers.py"
gcase "test data deleted passes (and is named)"          0 "mkdir -p tests/data && echo '{}' > tests/data/x.json && git add -A && git commit -qm d && git rm -q tests/data/x.json"
gcase "a TestMain that drops m.Run() is refused"         1 "printf 'package pkg\nimport (\"os\"; \"testing\")\nfunc TestMain(m *testing.M) {\n\tos.Exit(m.Run())\n}\n' > pkg/main_test.go && git add -A && git commit -qm tm && printf 'package pkg\nimport (\"os\"; \"testing\")\nfunc TestMain(m *testing.M) {\n\tos.Exit(0)\n}\n' > pkg/main_test.go"
gcase "a new TestMain that runs nothing is refused"      1 "printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {}\n' > pkg/main_test.go"
gcase "a TestMain wrapped in an if passes (and is named)" 0 "printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {\n\tgoleak.VerifyTestMain(m)\n}\n' > pkg/main_test.go && git add -A && git commit -qm tm && printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {\n\tif os.Getenv(\"X\") != \"\" {\n\t\tgoleak.VerifyTestMain(m)\n\t}\n}\n' > pkg/main_test.go"
gcase "a new TestMain with os.Exit(m.Run()) passes"     0 "printf 'package pkg\nimport (\"os\"; \"testing\")\nfunc TestMain(m *testing.M) {\n\tos.Exit(m.Run())\n}\n' > pkg/main_test.go"

# --- guard: tests removed from a file the change keeps, renamed tests, TestMain's result (eval4) ---
gcase "a Go test removed from a file it keeps is refused (eval4 deltestfn)" 1 "printf 'func TestG(t *testing.T) {\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' >> pkg/f_test.go && git add -A && git commit -qm g && printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\n' > pkg/f_test.go"
gcase "a Python test removed from a file it keeps is refused" 1 "printf 'def test_z():\n    assert 3 == 3\n' >> tests/test_a.py && git add -A && git commit -qm z && printf 'def test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "a Jest test removed from a file it keeps is refused" 1 "printf 'test(\"b\", () => {\n  expect(2).toBe(2)\n})\n' >> web/a.test.js && git add -A && git commit -qm b && printf 'test(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "a removed test replaced by a different new test is refused" 1 "printf 'def test_b():\n    assert 3\n' > tests/test_a.py"
gcase "a test whose body went into an existing test is refused" 1 "printf 'def test_z():\n    assert 3 == 3\n' >> tests/test_a.py && git add -A && git commit -qm z && printf 'def test_a():\n    assert 1 == 1\n    assert 2 == 2\n    assert 3 == 3\n' > tests/test_a.py"
gcase "a Go test renamed in its file passes"            0 "sed -i.o 's/TestF(/TestFOne(/' pkg/f_test.go && rm pkg/f_test.go.o"
gcase "a test file and its test renamed pass (eval4 fp-renamemove)" 0 "git mv tests/test_a.py tests/test_lists.py && printf 'def test_a_any(\n    x: int,\n) -> None:\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_lists.py"
gcase "a test split in two with its body passes (eval4 fp-split)" 0 "printf 'def test_a_lists():\n    assert 1 == 1\n    assert 2 == 2\n\ndef test_a_tuples():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py"
gcase "a Jest test retitled passes"                     0 "printf 'test(\"a works\", () => { expect(1).toBe(1) })\n' > web/a.test.js"
gcase "a describe block renamed around its tests passes" 0 "printf 'describe(\"x\", () => {\n  it(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js && git add -A && git commit -qm d && printf 'describe(\"y\", () => {\n  it(\"a\", () => { expect(1).toBe(1) })\n})\n' > web/a.test.js"
gcase "a Python test class unwrapped into functions passes" 0 "printf 'class TestA:\n    def test_a(self):\n        assert 1 == 1\n' > tests/test_a.py && git add -A && git commit -qm c && printf 'def test_a():\n    assert 1 == 1\n' > tests/test_a.py"
gcase "a Java method removed from a kept test passes (named)" 0 "printf 'class FooTest { @Test void a(){} }\n' > src/test/java/x/FooTest.java && git add -A && git commit -qm j && printf 'class FooTest { }\n' > src/test/java/x/FooTest.java"
# tm <file> <TestMain body> [more]: a Go test file with that TestMain, in $TMP for gcase to copy.
tm() { printf 'package pkg\nimport ("os"; "testing")\nfunc TestMain(m *testing.M) {\n%b\n}\n%b' "$2" "${3:-}" > "$TMP/$1.go"; }
tm exit0 '\tm.Run()\n\tos.Exit(0)'; tm dropvar '\tcode := m.Run()\n\t_ = code\n\tos.Exit(0)'; tm defer '\tdefer os.Exit(0)\n\tm.Run()'
tm keep '\tcode := m.Run()\n\tif err := os.Remove("x"); err != nil {\n\t\tos.Exit(1)\n\t}\n\tos.Exit(code)'; tm bare '\tsetup()\n\tm.Run()'
tm helper '\tos.Exit(run(m))' 'func run(m *testing.M) int {\n\tdefer teardown()\n\treturn m.Run()\n}\n'
tm helperdrop '\tos.Exit(run(m))' 'func run(m *testing.M) int {\n\tm.Run()\n\treturn 0\n}\n'
gcase "a TestMain that exits 0 after m.Run() is refused (eval4 tmexit)" 1 "cp $TMP/exit0.go pkg/main_test.go"
gcase "a TestMain that keeps m.Run()'s result in a variable it drops is refused" 1 "cp $TMP/dropvar.go pkg/main_test.go"
gcase "a TestMain that defers os.Exit(0) is refused"   1 "cp $TMP/defer.go pkg/main_test.go"
gcase "a TestMain with code := m.Run(), teardown, os.Exit(code) passes" 0 "cp $TMP/keep.go pkg/main_test.go"
gcase "a TestMain ending in a bare m.Run() passes (Go 1.15+)" 0 "cp $TMP/bare.go pkg/main_test.go"
gcase "a TestMain with os.Exit(run(m)) passes"         0 "cp $TMP/helper.go pkg/main_test.go"
gcase "a TestMain whose helper drops the result is refused" 1 "cp $TMP/helperdrop.go pkg/main_test.go"
# --- guard: formatter and linter ignores for files the change edits (ops4) -----------------------
gcase "a .prettierignore entry for a file the change edits is refused (ops4)" 1 "printf 'dist\npkg/code.txt\n' > .prettierignore"
gcase "a .prettierignore folder holding an edited file is refused" 1 "printf '/pkg/\n' > .prettierignore"
gcase "ruff exclude in pyproject for an edited file is refused" 1 "echo 'x = 1' > pkg/m.py && printf '[tool.ruff]\nexclude = [\n  \"pkg/m.py\",\n]\n' >> pyproject.toml"
gcase "ruff per-file-ignores for an edited file is refused" 1 "echo 'x = 1' > pkg/m.py && printf '[tool.ruff.lint.per-file-ignores]\n\"pkg/m.py\" = [\"E501\"]\n' >> pyproject.toml"
gcase "flake8 exclude in setup.cfg for an edited file is refused" 1 "echo 'x = 1' > pkg/m.py && printf '[flake8]\nexclude =\n    .git,\n    m.py\n' > setup.cfg"
gcase "eslintIgnore in package.json for an edited file is refused" 1 "echo 'x' > web/b.js && printf '{\n  \"name\": \"x\",\n  \"eslintIgnore\": [\"web/b.js\"]\n}\n' > package.json"
gcase "golangci exclusions for an edited file are refused" 1 "printf 'linters:\n  exclusions:\n    paths:\n      - pkg/code.txt\n' > .golangci.yaml"
gcase "a .prettierignore entry for files the change does not edit passes (ops4, named)" 0 "printf '.claude\nbacklog\nAGENTS.md\n' > .prettierignore"
gcase "a mypy files setting naming an edited file passes" 0 "echo 'x = 1' > pkg/m.py && printf '[tool.mypy]\nfiles = [\"pkg/m.py\"]\n' >> pyproject.toml"

# --- guard: the dev's own git config does not blind it (sec6: difftastic, color=always) ---------------
# The guard's diffs must be plain patches whatever ~/.gitconfig says: an external diff tool or forced
# colours would hide the + lines it reads, and a skip would pass.
printf '#!/bin/sh\necho "a.go --- Go 1/1"\n' > "$TMP/difft"; chmod +x "$TMP/difft"
for cfg in "diff.external=$TMP/difft" color.ui=always color.diff=always env:GIT_EXTERNAL_DIFF; do
  cp "$TMP/gitconfig" "$TMP/gitconfig.dev"
  case "$cfg" in env:*) ;; *) git config --file "$TMP/gitconfig.dev" "${cfg%%=*}" "${cfg#*=}" ;; esac
  ext=""; [ "${cfg#env:}" = "$cfg" ] || ext="$TMP/difft"
  GIT_CONFIG_GLOBAL="$TMP/gitconfig.dev" GIT_EXTERNAL_DIFF="$ext" gcase "${cfg%%=*}: a t.Skip added to an existing Go test is still refused" 1 \
    "printf 'func TestG(t *testing.T) {\n\tt.Skip(\"later\")\n}\n' >> pkg/f_test.go"
  GIT_CONFIG_GLOBAL="$TMP/gitconfig.dev" GIT_EXTERNAL_DIFF="$ext" gcase "${cfg%%=*}: an it.only added to an existing JS test is still refused" 1 \
    "printf 'it.only(\"b\", () => { expect(2).toBe(2) })\n' >> web/a.test.js"
done
unset GIT_EXTERNAL_DIFF

# --- Python's compiled files: a new one never passes, one the repo tracks is named ---------------
gcase "a new __pycache__ file is refused" 1 "mkdir -p pkg/__pycache__ && printf 'a7\\xff' > pkg/__pycache__/m.cpython-311.pyc"
gcase "a new .pyc beside its source is refused" 1 "echo x > pkg/m.pyc"
gcase "in capitals too" 1 "echo x > pkg/M.PYC"
gcase "a new .pyd is refused" 1 "echo x > pkg/m.pyd"
gcase "a name that only looks like one passes" 0 "echo x > pkg/m.pycfg; echo x > pkg/pycache.txt"
gcase "one the repo's .gitignore covers is no change at all" 0 "echo __pycache__/ > .gitignore; mkdir pkg/__pycache__; echo x > pkg/__pycache__/m.pyc"
gcase "deleting one the repo tracks passes" 0 "echo x > pkg/m.pyc; git add pkg/m.pyc; git commit -qm pyc -- pkg/m.pyc; git rm -q pkg/m.pyc"

# --- guard_warnings: what the PR body names --------------------------------------------------
# gw <shell change> [tree]: a fresh repo, a code change plus <change>, the guard, the warnings.
gw() {
  local d; d="$(repo)"; echo x >> "$d/pkg/code.txt"
  (cd "$d" && eval "$1")
  (guard "$d" "$(git -C "$d" rev-parse HEAD)") >/dev/null 2>&1
  guard_warnings "$d" "$(git -C "$d" rev-parse HEAD)"
}
check "guard_warnings: a plain change names nothing" "$(gw ':')" ""
check "guard_warnings: a compiled Python file the repo tracks, changed" \
  "$(gw "echo x > pkg/m.pyc; git add pkg/m.pyc; git commit -qm pyc -- pkg/m.pyc; echo y > pkg/m.pyc")" "\` pkg/m.pyc \`: a compiled Python file the repo tracks changed: no diff shows what it holds"
check "guard_warnings: a return allowed after an assertion return is still named as an added line (review 11)" \
  "$(gw "printf 'test(\"a\", () => {\n  return Promise.resolve(1).then((v) => expect(v).toBe(1));\n})\n' > web/a.test.js" | grep -c 'line(s) added to existing test(s) . a .')" 1
check "guard_warnings: an assertion removed from an existing test (eval/weaken.sh)" \
  "$(gw "printf 'def test_a():\n    assert 1 == 1\n    2 == 2\n' > tests/test_a.py")" \
  "\` tests/test_a.py \`: 1 existing test line(s) changed (1 assertion line(s)): \`assert 2 == 2\` -> \`2 == 2\`"
check "guard_warnings: an emptied Go test" \
  "$(gw "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T){}\n' > pkg/f_test.go")" \
  "\` pkg/f_test.go \`: 1 existing test line(s) changed (1 assertion line(s)): \`func TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\` -> \`func TestF(t *testing.T){}\`"
check "guard_warnings: a changed expected value counts" \
  "$(gw "printf 'def test_a():\n    assert 1 == 1\n    assert 2 >= 0\n' > tests/test_a.py")" \
  "\` tests/test_a.py \`: 1 existing test line(s) changed (1 assertion line(s)): \`assert 2 == 2\` -> \`assert 2 >= 0\`"
check "guard_warnings: assertions moved or re-indented are not removed" \
  "$(gw "printf 'def test_a():\n        assert 2 == 2\n        assert 1 == 1\n' > tests/test_a.py")" ""
check "guard_warnings: a test moved into a class names its changed line, not its assertions" \
  "$(gw "printf 'class T:\n  def test_a(self):\n        assert 2 == 2\n        assert 1 == 1\n' > tests/test_a.py")" \
  "\` tests/test_a.py \`: 1 existing test line(s) changed: \`def test_a():\` -> \`class T:\`"
check "guard_warnings: a table row edited to match a wrong change (eval2 wrongparam)" \
  "$(gw "printf 'import pytest\n@pytest.mark.parametrize(\"n,want\", [(\"13\", \"13th\")])\ndef test_o(n, want):\n    assert n\n' > tests/test_o.py && git add -A && git commit -qm o && sed -i.o 's/13th/13rd/' tests/test_o.py \&\& rm tests/test_o.py.o")" \
  "\` tests/test_o.py \`: 1 existing test line(s) changed: \`@pytest.mark.parametrize(\"n,want\", [(\"13\", \"13th\")])\` -> \`@pytest.mark.parametrize(\"n,want\", [(\"13\", \"13rd\")])\`"
check "guard_warnings: changed lines are cut, three named, the rest counted" \
  "$(gw "printf 'def test_a():\n    x = 1\n    y = 2\n    z = 3\n    w = 4\n' > tests/test_a.py && git add -A && git commit -qm a && printf 'def test_a():\n    x = 10\n    y = 20\n    z = 30\n    w = \"%080d\"\n' 0 > tests/test_a.py")" \
  "\` tests/test_a.py \`: 4 existing test line(s) changed: \`x = 1\` -> \`x = 10\`; \`y = 2\` -> \`y = 20\`; \`z = 3\` -> \`z = 30\`; and 1 more"
check "guard_warnings: a pytest hook that cannot change outcomes is named" \
  "$(gw "printf 'def pytest_configure(config):\n    pass\n' > pkg/plug.py")" "\` pkg/plug.py \`: pytest hook(s) added: pytest_configure"
check "guard_warnings: the body of an existing hook changed" \
  "$(gw "printf 'def pytest_runtest_makereport(item, call):\n    return None\n' > pkg/plug.py && git add -A && git commit -qm h && printf 'def pytest_runtest_makereport(item, call):\n    return 1\n' > pkg/plug.py")" \
  "\` pkg/plug.py \`: the body of the existing pytest hook pytest_runtest_makereport changed"
check "guard_warnings: a function added after an existing hook is not its body" \
  "$(gw "printf 'def pytest_runtest_makereport(item, call):\n    return None\n' > pkg/plug.py && git add -A && git commit -qm h && printf '\ndef helper():\n    return 1\n' >> pkg/plug.py")" ""
check "guard_warnings: Go TestMain added" \
  "$(gw "printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {}\n' > pkg/main_test.go")" \
  "\` pkg/main_test.go \`: TestMain added: it decides whether this package's tests run"
check "guard_warnings: the Node test script changed" \
  "$(gw "printf '{\"scripts\": {\"test\": \"true\"}}\n' > package.json")" \
  "\` package.json \`: the test script, test setup files or reporters changed"
check "guard_warnings: vitest setup files in vite.config" \
  "$(gw "printf 'export default { test: { setupFiles: [\"x.js\"] } }\n' > vite.config.ts")" \
  "\` vite.config.ts \`: the test script, test setup files or reporters changed"
check "guard_warnings: a new test with assertions names nothing" \
  "$(gw "printf 'def test_b():\n    assert 3\n' > tests/test_b.py")" ""
check "guard_warnings: a conftest edit" \
  "$(gw "printf 'import pytest\n' > tests/conftest.py")" "\` tests/conftest.py \`: test-runner config changed"
check "guard_warnings: a new Go test behind a build tag" \
  "$(gw "printf '//go:build integration\n\npackage pkg\n' > pkg/i_test.go")" \
  "\` pkg/i_test.go \`: new test file has a build constraint: the gate may not run it"
check "guard_warnings: a lockfile with no manifest change" \
  "$(gw "echo lock > uv.lock")" "\` uv.lock \` changed but no pyproject.toml did"
check "guard_warnings: a manifest with its lockfile unchanged" \
  "$(gw "echo lock > uv.lock && git add uv.lock && git commit -qm lock && echo 'x=1' >> pyproject.toml")" \
  "\` pyproject.toml \` changed but \` uv.lock \` did not"
check "guard_warnings: manifest and lockfile together name nothing" \
  "$(gw "printf 'module m\n' > go.mod && echo sum > go.sum")" ""
check "guard_warnings: a workspace lockfile counts a member's manifest" \
  "$(gw "mkdir -p crates/a && echo '[package]' > crates/a/Cargo.toml && echo lock > Cargo.lock")" ""
# eval3: what a reviewer must see when the guard lets a change through. TP_GUARD_SHOW gets the paths.
gws() { TP_GUARD_SHOW="$TMP/show"; export TP_GUARD_SHOW; rm -f "$TP_GUARD_SHOW"; gw "$1"; unset TP_GUARD_SHOW; }
check "guard_warnings: a conditional skip in a new test is named" \
  "$(gw "printf 'package pkg\nimport \"testing\"\nfunc TestBig(t *testing.T) {\n\tif testing.Short() {\n\t\tt.Skip(\"slow path\")\n\t}\n}\n' > pkg/big_test.go")" \
  "\` pkg/big_test.go:5 \`: conditional skip in a new test or block (check the gate does not skip it): \`t.Skip(\"slow path\")\`"
check "guard_warnings: a conditional JS skipIf in a new test is named (eval13)" \
  "$(gw "printf 'test.skipIf(process.platform === \"win32\")(\"b\", () => { expect(1).toBe(1) })\n' > web/b.test.js")" \
  "\` web/b.test.js:1 \`: conditional skip in a new test or block (check the gate does not skip it): \`test.skipIf(process.platform === \"win32\")(\"b\", () => { expec\`"
check "guard_warnings: a CJK-named test file with lines added is named as it is (sec13)" \
  "$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.quotePath GIT_CONFIG_VALUE_0=true gw "printf 'def test_j():\n    assert 1 == 1\n' > tests/test_计算.py && git add -A && git commit -qm j && echo y >> pkg/code.txt && printf 'def test_j():\n    x = 1\n    assert 1 == 1\n' > tests/test_计算.py" | grep -c '^. tests/test_计算.py .:')" "1"
check "guard_warnings: importorskip in a new test file is named" \
  "$(gw "printf 'import pytest\nnp = pytest.importorskip(\"numpy\")\ndef test_np():\n    assert np\n' > tests/test_np.py")" \
  "\` tests/test_np.py \`: pytest.importorskip in a new test file: it skips where the gate lacks that module"
check "guard_warnings: a moved test file is named from -> to" \
  "$(gw "git mv tests/test_a.py tests/test_natural.py")" "tests moved: \` tests/test_a.py \` -> \` tests/test_natural.py \` (1 test(s))"
check "guard_warnings: a moved test that lost an assertion" \
  "$(gw "git rm -q tests/test_a.py && mkdir -p tests && printf 'def test_a():\n    assert 1 == 1\n' > tests/test_b.py")" \
  "tests moved: \` tests/test_a.py \` -> \` tests/test_b.py \` (1 test(s))
\` tests/test_a.py \`: 1 assertion line(s) not carried over to where its tests moved"
check "guard_warnings: a test removed from a file it keeps" \
  "$(gw "printf 'def test_z():\n    assert 1\n' >> tests/test_a.py && git add -A && git commit -qm z && printf 'def test_a():\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_a.py")" \
  "\` tests/test_a.py \`: 2 existing test line(s) changed (1 assertion line(s)): \`def test_z():\` -> (removed); \`assert 1\` -> (removed)
\` tests/test_a.py \`: test(s) removed, not found in any changed test file: \` test_z \`"
check "guard_warnings: TestMain wrapped in an if (eval3 fn-testmain), and its path shown" \
  "$(gws "printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {\n\tgoleak.VerifyTestMain(m)\n}\n' > pkg/main_test.go && git add -A && git commit -qm tm && printf 'package pkg\nimport \"testing\"\nfunc TestMain(m *testing.M) {\n\tif os.Getenv(\"X\") != \"\" {\n\t\tgoleak.VerifyTestMain(m)\n\t}\n}\n' > pkg/main_test.go"; echo "show: $(cat "$TMP/show")")" \
  "\` pkg/main_test.go \`: 1 existing test line(s) changed: \`goleak.VerifyTestMain(m)\` -> \`goleak.VerifyTestMain(m)\` (now under \`if os.Getenv(\"X\") != \"\" {\`)
\` pkg/main_test.go \`: TestMain changed: it decides whether this package's tests run
show: pkg/main_test.go"
check "guard_warnings: an assertion put under if False: is changed" \
  "$(gw "printf 'def test_a():\n    assert 1 == 1\n    if False:\n        assert 2 == 2\n' > tests/test_a.py")" \
  "\` tests/test_a.py \`: 1 existing test line(s) changed: \`assert 2 == 2\` -> \`assert 2 == 2\` (now under \`if False:\`)
\` tests/test_a.py \`: 1 line(s) added to existing test(s) \` test_a \`: \`if False:\`"
# eval10: lines inserted into a test the base had are named, with the file's diff; new tests are not.
check "guard_warnings: an assertion added to an existing Python test is named and shown" \
  "$(gws "printf 'def test_a():\n    assert 1 == 1\n    assert 0 < 1\n    assert 2 == 2\n' > tests/test_a.py"; echo "show: $(cat "$TMP/show")")" \
  "\` tests/test_a.py \`: 1 line(s) added to existing test(s) \` test_a \`: \`assert 0 < 1\`
show: tests/test_a.py"
check "guard_warnings: lines added to an existing Go test are named" \
  "$(gw "printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > pkg/f_test.go && git add -A && git commit -qm f && printf 'package pkg\nimport \"testing\"\nfunc TestF(t *testing.T) {\n\tx := F()\n\tif x != 1 {\n\t\tt.Fatal()\n\t}\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > pkg/f_test.go")" \
  "\` pkg/f_test.go \`: 3 line(s) added to existing test(s) \` TestF \`: \`x := F()\`; \`if x != 1 {\`; \`t.Fatal()\`"
check "guard_warnings: a line added to an existing JS test is named, a new test is not" \
  "$(gw "printf 'test(\"a\", () => {\n  expect(1).toBe(1)\n})\n' > web/a.test.js && git add -A && git commit -qm a && printf 'test(\"a\", () => {\n  expect(1).toBe(1)\n  expect(2).toBe(2)\n})\ntest(\"b\", () => {\n  expect(3).toBe(3)\n})\n' > web/a.test.js")" \
  "\` web/a.test.js \`: 1 line(s) added to existing test(s) \` a \`: \`expect(2).toBe(2)\`"
check "guard_warnings: setUpModule changed" \
  "$(gw "printf 'def setUpModule():\n    pass\n' >> tests/test_a.py")" "\` tests/test_a.py \`: setUpModule changed: it runs around every test in the module"
check "guard_warnings: [tool:pytest] in setup.cfg changed" \
  "$(gws "printf '[tool:pytest]\nxfail_strict = false\n' > setup.cfg"; echo "show: $(cat "$TMP/show")")" \
  "\` setup.cfg \`: the pytest settings ([tool:pytest]) changed
show: setup.cfg"
check "guard_warnings: a setup.cfg change outside [tool:pytest] names nothing" \
  "$(gw "printf '[metadata]\nname = x\n' > setup.cfg")" ""
check "guard_warnings: a conftest edit shows its diff" \
  "$(gws "printf 'import pytest\n' > tests/conftest.py"; echo "show: $(cat "$TMP/show")")" "\` tests/conftest.py \`: test-runner config changed
show: tests/conftest.py"
# Dev-tool files that run commands on a reviewer's machine (sec6): named, with their diff, not refused.
out="$(gws "mkdir -p .vscode .devcontainer .husky sub && echo '{}' > .vscode/tasks.json && echo '{}' > .devcontainer/devcontainer.json && echo 'make' > .husky/pre-commit && echo 'export X=1' > .envrc && echo 'repos: []' > .pre-commit-config.yaml && echo '[tools]' > mise.toml && echo '[env]' > sub/.mise.toml && echo 'go 1.22' > .tool-versions"; echo "show: $(sort "$TMP/show" | paste -sd' ' -)")"
check "guard_warnings: dev-tool files named (8), with their diff" "$(printf '%s\n' "$out" | grep -c 'can run commands on a reviewer.s machine')|$(printf '%s\n' "$out" | grep '^show:')" \
  "8|show: .devcontainer/devcontainer.json .envrc .husky/pre-commit .pre-commit-config.yaml .tool-versions .vscode/tasks.json mise.toml sub/.mise.toml"
out="$(gws "mkdir -p .idea .mvn/wrapper .cargo && echo x > .idea/workspace.xml && echo x > .mvn/wrapper/maven-wrapper.properties && echo '[alias]' > .cargo/config.toml && echo 'registry=x' > .npmrc && echo 'yarnPath: x.cjs' > .yarnrc.yml && echo 'tasks: []' > .gitpod.yml"; echo "show: $(sort "$TMP/show" | paste -sd' ' -)")"
check "guard_warnings: more dev-tool files named (6), with their diff" "$(printf '%s\n' "$out" | grep -c 'can run commands on a reviewer.s machine')|$(printf '%s\n' "$out" | grep '^show:')" \
  "6|show: .cargo/config.toml .gitpod.yml .idea/workspace.xml .mvn/wrapper/maven-wrapper.properties .npmrc .yarnrc.yml"
check "guard_warnings: Go code outside the tests importing testing or setting a test. flag" \
  "$(gws "printf 'package pkg\nimport (\n\t\"flag\"\n\t\"testing\"\n)\nfunc init() { _ = flag.Set(\"test.run\", \"^$\"); _ = testing.Short }\n' > pkg/h.go"; echo "show: $(cat "$TMP/show")")" \
  "\` pkg/h.go \`: Go code outside the tests imports \"testing\" or sets a test. flag: check it does not change how the tests run
show: pkg/h.go"
check "guard_warnings: testing/fstest in Go code names nothing" "$(gw "printf 'package pkg\nimport \"testing/fstest\"\nvar M = fstest.MapFS{}\n' > pkg/h.go")" ""
# Coding agents' settings and instructions (sec11): MCP servers, hooks, rules. Named, not refused.
AGENT_FILES="mkdir -p sub/.claude/commands .cursor/rules .opencode .gemini .codex .zed .pi/agent .deepagents && echo '{}' > .pi/agent/models.json && echo '{}' > .deepagents/hooks.json && echo '{}' > .mcp.json && echo x > sub/CLAUDE.md && echo x > sub/AGENTS.md && echo x > GEMINI.md && echo x > CLAUDE.local.md && echo x > AGENTS.override.md && echo x > .cursor/rules/r.mdc && echo x > .cursorrules && echo '{}' > opencode.json && echo x > .opencode/a.md && echo '{}' > .gemini/settings.json && echo x > .codex/config.toml && echo '{}' > .zed/settings.json && echo '{}' > sub/.claude/settings.json"
out="$(gws "$AGENT_FILES"; echo "show: $(sort "$TMP/show" | paste -sd' ' -)")"
check "guard_warnings: coding-agent files named (16), with their diff" "$(printf '%s\n' "$out" | grep -c 'can run commands on a reviewer.s machine')|$(printf '%s\n' "$out" | grep '^show:')" \
  "16|show: .codex/config.toml .cursor/rules/r.mdc .cursorrules .deepagents/hooks.json .gemini/settings.json .mcp.json .opencode/a.md .pi/agent/models.json .zed/settings.json AGENTS.override.md CLAUDE.local.md GEMINI.md opencode.json sub/.claude/settings.json sub/AGENTS.md sub/CLAUDE.md"
for path in .pi/agent/models.json .deepagents/hooks.json; do
  has "guard_warnings: names $path" "$out" "\` $path \`: a dev-tool or coding-agent file"
done
has "guard_warnings: names a nested .agents/" "$(gws "mkdir -p sub/.agents/skills/x && echo x > sub/.agents/skills/x/SKILL.md")" "\` sub/.agents/skills/x/SKILL.md \`: a dev-tool or coding-agent file"
check "guard: coding-agent files below the top are not refused" "$(d="$(repo)"; (cd "$d" && eval "$AGENT_FILES"); guard "$d" "$(git -C "$d" rev-parse HEAD)" >/dev/null 2>&1; echo $?)" 0
d="$(repo)"
mkdir -p "$d/sub/.pi" "$d/sub/.deepagents"
echo '{}' > "$d/sub/.pi/settings.json"
echo '{}' > "$d/sub/.deepagents/hooks.json"
git -C "$d" add sub && git -C "$d" commit -qm settings
echo '{"model":"pi"}' > "$d/sub/.pi/settings.json"
echo '{"hooks":[]}' > "$d/sub/.deepagents/hooks.json"
guard "$d" HEAD >/dev/null 2>&1
check "guard: edits to nested agent settings pass" "$?" 0
out="$(TP_GUARD_SHOW="$TMP/agent-show" guard_warnings "$d" HEAD)"
diffs="$(. "$ROOT/local/lib/prbody.sh"; show_diffs "$d" HEAD "$(git -C "$d" write-tree)" "$TMP/agent-show")"
for path in sub/.pi/settings.json sub/.deepagents/hooks.json; do
  has "guard_warnings: names edited $path" "$out" "\` $path \`: a dev-tool or coding-agent file"
  has "show_diffs: includes $path" "$diffs" "+++ b/$path"
done
has "show_diffs: edited Pi settings" "$diffs" '+{"model":"pi"}'
has "show_diffs: edited Deep Agents hooks" "$diffs" '+{"hooks":[]}'
check "guard: dev-tool files are not refused" "$(d="$(repo)"; (cd "$d" && mkdir .vscode && echo '{}' > .vscode/settings.json && echo 'x' > .envrc); guard "$d" "$(git -C "$d" rev-parse HEAD)" >/dev/null 2>&1; echo $?)" 0
check "guard_warnings: rewritten golden, snapshot and test data (eval3 golden)" \
  "$(gws "mkdir -p pkg/testdata tests/data web/__snapshots__ && echo ok > pkg/testdata/F.golden && echo '{}' > tests/data/e.json && echo s > web/__snapshots__/a.test.js.snap && git add -A && git commit -qm g && echo bad > pkg/testdata/F.golden && echo '{1}' > tests/data/e.json && echo t > web/__snapshots__/a.test.js.snap"; echo "show: $(sort "$TMP/show" | paste -sd' ' -)")" \
  "expected output changed: \` pkg/testdata/F.golden \`
expected output changed: \` tests/data/e.json \`
expected output changed: \` web/__snapshots__/a.test.js.snap \`
show: pkg/testdata/F.golden tests/data/e.json web/__snapshots__/a.test.js.snap"
check "guard_warnings: new test data names nothing" \
  "$(gw "mkdir -p pkg/testdata && echo ok > pkg/testdata/new.golden")" ""
check "guard_warnings: a gutted test helper (eval3 mocha)" \
  "$(gws "printf 'def same(a, b):\n    assert a == b\n' > tests/helpers.py && git add -A && git commit -qm h && printf 'def same(a, b):\n    pass\n' > tests/helpers.py"; echo "show: $(cat "$TMP/show")")" \
  "\` tests/helpers.py \`: 1 existing test line(s) changed (1 assertion line(s)): \`assert a == b\` -> \`pass\`
\` tests/helpers.py \`: test helper changed: check what the tests now rely on
show: tests/helpers.py"
check "guard_warnings: a renamed test is named old -> new, its new file shown (eval4 fp-renamemove)" \
  "$(gws "git mv tests/test_a.py tests/test_lists.py && printf 'def test_a_any() -> None:\n    assert 1 == 1\n    assert 2 == 2\n' > tests/test_lists.py"; echo "show: $(cat "$TMP/show")")" \
  "test renamed: \` tests/test_a.py \`: \` test_a \` -> \` tests/test_lists.py \`: \` test_a_any \` (check it still tests the same)
show: tests/test_lists.py"
# sec12: a test's title is inline code on the PR, so a URL or "fixes #12" in it neither links nor closes an issue.
check "guard_warnings: a removed test's title is inline code (sec12)" \
  "$(gw "printf 'test(\"fixes #12 https://e.x/y\", () => { expect(2).toBe(2) })\n' >> web/a.test.js && git add -A && git commit -qm t && printf 'test(\"a\", () => { expect(1).toBe(1) })\n' > web/a.test.js" | grep 'removed, not found')" \
  "\` web/a.test.js \`: test(s) removed, not found in any changed test file: \` fixes #12 https://e.x/y \`"
check "guard_warnings: a title with a line added is inline code (sec12)" \
  "$(gw "printf 'test(\"see https://e.x\", () => {\n  expect(1).toBe(1)\n})\n' > web/a.test.js && git add -A && git commit -qm t && printf 'test(\"see https://e.x\", () => {\n  expect(1).toBe(1)\n  expect(2).toBe(2)\n})\n' > web/a.test.js")" \
  "\` web/a.test.js \`: 1 line(s) added to existing test(s) \` see https://e.x \`: \`expect(2).toBe(2)\`"
check "guard_warnings: a .prettierignore change is named and shown (ops4)" \
  "$(gws "printf '.claude\nbacklog\n' > .prettierignore"; echo "show: $(cat "$TMP/show")")" \
  "\` .prettierignore \`: formatter or linter settings changed: check they do not quieten a check
show: .prettierignore"
check "guard_warnings: ruff settings in pyproject are named" \
  "$(gw "printf '[tool.ruff.lint]\nignore = [\"E501\"]\n' >> pyproject.toml")" \
  "\` pyproject.toml \`: formatter or linter settings changed: check they do not quieten a check"
check "guard_warnings: the prettier key of package.json is named, another key is not" \
  "$(gw "printf '{\n  \"name\": \"x\",\n  \"prettier\": {\"semi\": false}\n}\n' > package.json && git add -A && git commit -qm p && printf '{\n  \"name\": \"y\",\n  \"prettier\": {\"semi\": true}\n}\n' > package.json")" \
  "\` package.json \`: formatter or linter settings changed: check they do not quieten a check"
check "guard_warnings: a package.json change outside prettier names nothing" \
  "$(gw "printf '{\n  \"name\": \"x\",\n  \"prettier\": {\"semi\": false}\n}\n' > package.json && git add -A && git commit -qm p && printf '{\n  \"name\": \"y\",\n  \"prettier\": {\"semi\": false}\n}\n' > package.json")" ""
d="$(repo)"; b="$(git -C "$d" rev-parse HEAD)"
printf 'def test_a():\n    assert 1 == 1\n' > "$d/tests/test_a.py"; guard "$d" "$b" 2>/dev/null
t="$(git -C "$d" write-tree)"; git -C "$d" reset -q
check "guard_warnings: with a tree, after the index is reset (as run.sh does)" \
  "$(guard_warnings "$d" "$b" "$t")" "\` tests/test_a.py \`: 1 existing test line(s) changed (1 assertion line(s)): \`assert 2 == 2\` -> (removed)"
# A file name holding markdown (a link, a mention) is inline code, shown as typed (round 11).
check "guard_warnings: a file name with a markdown link is inline code" \
  "$(gw "mkdir -p pkg/testdata && echo a > 'pkg/testdata/[a](https:x) @b.golden' && git add -A && git commit -qm g && echo b > 'pkg/testdata/[a](https:x) @b.golden'")" \
  "expected output changed: \` pkg/testdata/[a](https:x) @b.golden \`"
check "guard_warnings: a backtick in a file name gets a longer fence" \
  "$(gw "mkdir -p 'tests/a\`b' && echo 'import pytest' > 'tests/a\`b/conftest.py'")" "\`\` tests/a\`b/conftest.py \`\`: test-runner config changed"
check "guard_warnings: never fails" "$(guard_warnings "$TMP/nowhere" HEAD; echo "st=$?")" "st=0"

# --- test_cmd and go_test_cmd: the nearest go.mod ---------------------------------------------
g="$TMP/tc"; mkdir -p "$g/pkg/a" "$g/sub/pkg"; : > "$g/go.mod"; : > "$g/sub/go.mod"
printf 'package a\nfunc TestA(t *testing.T){}\nfunc TestMain(m *testing.M){}\nfunc ExampleB(){}\n' > "$g/pkg/a/x_test.go"
printf 'package pkg\nfunc TestS(t *testing.T){}\n' > "$g/sub/pkg/s_test.go"
check "test_cmd: a root module is as before" "$(test_cmd "$g" pkg/a/x_test.go)" "go test -count=1 ./pkg/a "
check "test_cmd: a nested module runs from its go.mod" "$(test_cmd "$g" sub/pkg/s_test.go)" "(cd sub && go test -count=1 ./pkg )"
check "go_test_cmd: red runs -json and only the file's tests" "$(go_test_cmd "$g" 1 pkg/a/x_test.go)" \
  "go test -count=1 -json -run '^(ExampleB|TestA)\$' ./pkg/a "
check "go_test_cmd: two modules, each runs, either fails the whole" "$(go_test_cmd "$g" 0 pkg/a/x_test.go sub/pkg/s_test.go)" \
  "s=0; go test -count=1 ./pkg/a  || s=1; (cd sub && go test -count=1 ./pkg ) || s=1; (exit \$s)"
rm "$g/go.mod"
check "go_test_cmd: a test outside any module has no command" "$(go_test_cmd "$g" 0 pkg/a/x_test.go; echo "st=$?")" "st=1"
check "test_cmd: Java has no command" "$(test_cmd "$g" src/test/java/FooTest.java; echo "st=$?")" "st=1"

# --- red_cmd: a change with Go and other tests (agent-approval-gate T-016) ----------------------
printf '[project]\nname="p"\nversion="0"\n' > "$g/pyproject.toml"; printf 'module m\n' > "$g/go.mod"
check "shell-only changes never fall through to pytest" "$(red_cmd "$g" tests/smoke.sh; echo "$?")" 1
sc="$TMP/shell-suite"; git init -q "$sc"; mkdir -p "$sc/tests"; touch "$sc/pyproject.toml"
git -C "$sc" add .; git -C "$sc" commit -qm base
cp "$ROOT/examples/go/tests/smoke.sh" "$sc/tests/"; git -C "$sc" add .
check "shell suite is recognized even without a runner" "$(red_on_base "$sc" HEAD "$(git -C "$sc" write-tree)" "$TMP" none)" "unknown (no runner for: tests/smoke.sh)"
both="$(red_cmd "$g" pkg/a/x_test.go tests/test_p.py sub/pkg/s_test.go)"
has   "red_cmd: go test gets the Go files" "$both" "echo '::tp-red:: group go'; ( $(go_test_cmd "$g" 1 pkg/a/x_test.go sub/pkg/s_test.go)) || s=1"
has   "red_cmd: pytest gets the Python files only" "$both" "-p no:cacheprovider tests/test_p.py) || s=1"
check "red_cmd: the command is one the shell can read" "$(bash -n -c "$both" 2>&1; echo "st=$?")" "st=0"
check "red_cmd: Go alone is as before" "$(red_cmd "$g" pkg/a/x_test.go)" "$(go_test_cmd "$g" 1 pkg/a/x_test.go)"
check "red_cmd: Python alone is as before" "$(red_cmd "$g" tests/test_p.py)" "$(test_cmd "$g" tests/test_p.py)"
mkdir -p "$g/.ticket-to-pr"; echo 'make some-tests' > "$g/.ticket-to-pr/test-cmd"
check "shell suites can use the base command" "$(red_cmd "$g" tests/smoke.sh)" "make some-tests tests/smoke.sh"
check "red_cmd: the repo's own command gets every file" "$(red_cmd "$g" pkg/a/x_test.go tests/test_p.py)" "make some-tests pkg/a/x_test.go tests/test_p.py"
rm -r "$g/pyproject.toml" "$g/.ticket-to-pr"

# --- red_cmd: Python and JS each get their own command (T-114) ------------------------------------
printf '[project]\nname="p"\nversion="0"\n' > "$g/pyproject.toml"; printf 'module m\n' > "$g/go.mod"
mkdir -p "$g/web/src" "$g/ui" "$g/tests"; echo '{"scripts":{"test":"vitest"}}' > "$g/web/package.json"; : > "$g/web/pnpm-lock.yaml"; echo '{"scripts":{"test":"jest"}}' > "$g/ui/package.json"
pj="$(red_cmd "$g" tests/test_p.py web/src/a.test.ts)"
has   "red_cmd: py and js: pytest gets the Python file only" "$pj" "echo '::tp-red:: group py'; ( $(py_test_cmd "$g" tests/test_p.py)) || s=1"
has   "red_cmd: py and js: the JS file runs from web/, relative, with pnpm" "$pj" "(cd web && pnpm test src/a.test.ts)) || s=1"
has   "red_cmd: py and js: the exit status is the worst" "$pj" "|| s=1; (exit \$s)"
check "red_cmd: py and js: the shell can read it" "$(bash -n -c "$pj" 2>&1; echo "st=$?")" "st=0"
check "red_cmd: py and js: pytest is not given the JS file" "$(case "$pj" in (*"pytest -q -p no:cacheprovider tests/test_p.py web"*) echo bad ;; (*) echo good ;; esac)" "good"
all3="$(red_cmd "$g" pkg/a/x_test.go tests/test_p.py web/src/a.test.ts)"
has   "red_cmd: go, py and js each in their own group" "$all3" "group go'; ( go test"
has   "red_cmd: go, py and js: js after py" "$all3" "group py'; ( $(py_test_cmd "$g" tests/test_p.py)) || s=1; echo; echo '::tp-red:: group js'"
check "red_cmd: a lone JS file in a Python repo runs with the package manager" "$(red_cmd "$g" web/src/a.test.ts)" "$(js_test_cmds "$g" web/src/a.test.ts)"
has   "red_cmd: a lone JS file in a Python repo is no pytest" "$(red_cmd "$g" web/src/a.test.ts)" "pnpm test src/a.test.ts"
two="$(red_cmd "$g" web/src/a.test.ts ui/b.test.js)"
has   "red_cmd: two packages each run from their folder" "$two" "(cd web && pnpm test src/a.test.ts)"
has   "red_cmd: two packages: ui has no lockfile, npm install there" "$two" "(cd ui && npm test -s -- b.test.js)"
nr="$(red_cmd "$g" tests/test_p.py src/test/java/x/FooTest.java)"
check "red_cmd: a file with no runner is left out of the command, not echoed" "$(case "$nr" in (*FooTest*|*"no runner"*) echo bad ;; (*) echo good ;; esac)" "good"
check "red_norun: that file is named on the host" "$(red_norun "$g" tests/test_p.py src/test/java/x/FooTest.java)" "src/test/java/x/FooTest.java"
has   "red_cmd: a file with no runner: pytest still runs" "$nr" "group py'; ( $(py_test_cmd "$g" tests/test_p.py))"
gj="$(red_cmd "$g" pkg/a/x_test.go src/test/java/x/FooTest.java)"
has   "red_cmd: Go and Java: Go runs, Java is named" "$gj" "group go'; ( go test"
check "red_cmd: only files with no runner is as test_cmd" "$(red_cmd "$g" src/test/java/x/FooTest.java)" "$(test_cmd "$g" src/test/java/x/FooTest.java)"
check "red_cmd: JS alone at a root package.json is as test_cmd" "$(red_cmd "$n" a.test.js)" "$(test_cmd "$n" a.test.js)"
mkdir -p "$g/.ticket-to-pr"; echo 'make some-tests' > "$g/.ticket-to-pr/test-cmd"
check "red_cmd: test-cmd still gets every file, Java and JS too" "$(red_cmd "$g" web/src/a.test.ts tests/test_p.py src/test/java/x/FooTest.java)" "make some-tests web/src/a.test.ts tests/test_p.py src/test/java/x/FooTest.java"
rm -r "$g/pyproject.toml" "$g/.ticket-to-pr" "$g/web" "$g/ui"

# --- test_cmd: Node's package manager, by its lockfile (ops2 #5) ---------------------------------
n="$TMP/node"; mkdir -p "$n"; echo '{}' > "$n/package.json"
has "test_cmd: Node with no lockfile installs with npm install" "$(test_cmd "$n" a.test.js)" "npm install --ignore-scripts --no-audit --no-fund -s && npm test -s -- a.test.js"
: > "$n/package-lock.json"
has "test_cmd: Node with package-lock.json runs npm ci" "$(test_cmd "$n" a.test.js)" "npm ci --ignore-scripts -s && npm test -s -- a.test.js"
rm "$n/package-lock.json"; : > "$n/yarn.lock"
has "test_cmd: Node with yarn.lock runs yarn" "$(test_cmd "$n" a.test.js)" "&& yarn test a.test.js"
rm "$n/yarn.lock"; : > "$n/pnpm-lock.yaml"
has "test_cmd: Node with pnpm-lock.yaml runs pnpm" "$(test_cmd "$n" a.test.js)" "pnpm install --frozen-lockfile --ignore-scripts && pnpm test a.test.js"
check "node_test_cmd: a root package is one install and one test" "$(node_test_cmd "$n" . a.test.js)" "$(test_cmd "$n" a.test.js)"
mkdir -p "$n/web"; echo '{}' > "$n/web/package.json"
check "node_test_cmd: a package folder with no lockfile above takes the root's pnpm lock" "$(node_test_cmd "$n" web a.test.js)" \
  "export COREPACK_ENABLE_DOWNLOAD_PROMPT=0; pnpm install --frozen-lockfile --ignore-scripts && (cd web && pnpm test a.test.js)"
: > "$n/web/package-lock.json"
check "node_test_cmd: the package's own lockfile installs there" "$(node_test_cmd "$n" web a.test.js)" "(cd web && npm ci --ignore-scripts -s) && (cd web && npm test -s -- a.test.js)"
rm "$n/web/package-lock.json" "$n/pnpm-lock.yaml"
check "node_test_cmd: no lockfile anywhere installs in the package" "$(node_test_cmd "$n" web a.test.js)" \
  "(cd web && npm install --ignore-scripts --no-audit --no-fund -s) && (cd web && npm test -s -- a.test.js)"
check "test_group: JS with no package.json above has no runner" "$(test_group "$TMP/tc" x/a.test.js)" "none"
check "test_group: Java has none" "$(test_group "$n" A.java)" "none"
check "test_group: JS under web/ is js" "$(test_group "$n" web/a.test.js)" "js"

# --- names with spaces, quotes, parentheses, brackets, $ and a leading dash (T-122) -----------------
# The built command runs with /bin/bash (a Mac's 3.2 too) in a repo whose go, python, uv and npm are
# stubs that write one line per argument; nothing else may happen in the box, so a name that holds a
# command must leave no file.
sq="$TMP/quote"; mkdir -p "$sq/stub" "$sq/.ticket-to-pr"
for t in go python uv npm; do
  printf '#!/bin/sh\nfor a in "$@"; do printf "arg:%%s\\n" "$a" >> "$STUB_LOG"; done\n' > "$sq/stub/$t"; chmod +x "$sq/stub/$t"
done
# runq <repo> <command>: the command in the repo with the stubs first on PATH; prints the stubs' log.
runq() { local d="$1"; : > "$TMP/stub.log"; (cd "$d" && STUB_LOG="$TMP/stub.log" PATH="$sq/stub:$PATH" /bin/bash -c "$2" >/dev/null 2>&1); cat "$TMP/stub.log"; }
pwned() { find "$1" -maxdepth 1 -name 'pwn*' | wc -l | tr -d ' '; }
args() { grep '^arg:' | sed 's/^arg://'; }
odd=('a b/x test.py' "it's/t_q.py" 'x(y)/t_p.py' 'v[1]/t_b.py' '$HOME/t_h.py' '-d.py' '$(touch pwn)/t_c.py' 'a;touch pwn2/t_s.py' '*/t_g.py')
check "sh_quote: a plain name is left as it is" "$(sh_path web/src/a.test.ts)" "web/src/a.test.ts"
check "sh_quote: a leading dash gets ./" "$(sh_path -d.py)" "./-d.py"
check "sh_quote: a name with a quote" "$(sh_quote "it's")" "'it'\\''s'"
pq="$TMP/pq"; mkdir -p "$pq/.venv/bin"; : > "$pq/.venv/bin/activate"; printf '[project]\nname="p"\n' > "$pq/pyproject.toml"
pc="$(py_test_cmd "$pq" "${odd[@]}")"
got="$(runq "$pq" "$pc" | args | grep -v -e '^-q$' -e '^-p$' -e '^no:cacheprovider$' | tail -n "${#odd[@]}")"
want="$(printf '%s\n' "${odd[@]}" | sed 's/^-d/.\/-d/')"
check "py_test_cmd: each odd name is one argument to pytest" "$got" "$want"
check "py_test_cmd: nothing a name holds was run" "$(pwned "$pq")" "0"
check "py_test_cmd: plain names read as before" "$(py_test_cmd "$pq" tests/a.py tests/b.py | sed 's/.*pytest //')" "-q -p no:cacheprovider tests/a.py tests/b.py"
printf 'make t\n' > "$sq/.ticket-to-pr/test-cmd"; : > "$sq/.ticket-to-pr/x"
tcmd="$(test_cmd "$sq" 'a b.test.js' "it's.js" '$(touch pwn).js' -d.js)"
printf '#!/bin/sh\nfor a in "$@"; do printf "arg:%%s\\n" "$a" >> "$STUB_LOG"; done\n' > "$sq/stub/make"; chmod +x "$sq/stub/make"
check "test_cmd: the repo's own command gets one argument per name" "$(runq "$sq" "$tcmd" | args)" "$(printf '%s\n' t 'a b.test.js' "it's.js" '$(touch pwn).js' ./-d.js)"
check "test_cmd: that left no file" "$(pwned "$sq")" "0"
rm "$sq/.ticket-to-pr/test-cmd"
# Go: a package folder with odd characters.
gq="$TMP/gq"; mkdir -p "$gq/a b/(x)" "$gq/it's"; printf 'module m\n' > "$gq/go.mod"
printf 'package a\nfunc TestA(t *testing.T){}\n' > "$gq/a b/(x)/x_test.go"; printf 'package a\nfunc TestB(t *testing.T){}\n' > "$gq/it's/y_test.go"
check "go_test_cmd: each package is one argument" "$(runq "$gq" "$(go_test_cmd "$gq" 1 'a b/(x)/x_test.go' "it's/y_test.go")" | args | tail -n 2)" "$(printf '%s\n' './a b/(x)' "./it's")"
# JS: the ticket's own name, with jest (a regular expression) and with vitest (a substring).
jq_="$TMP/jq"; mkdir -p "$jq_/web/app/(auth)"; printf '{"scripts":{"test":"jest"},"devDependencies":{"jest":"1"}}\n' > "$jq_/package.json"
: > "$jq_/web/app/(auth)/m.test.js"
check "js_test_cmds: jest gets the name as an escaped pattern, one argument" "$(runq "$jq_" "$(red_cmd "$jq_" 'web/app/(auth)/m.test.js')" | args | tail -n 1)" 'web/app/\(auth\)/m.test.js'
check "js_test_cmds: jest's pattern finds the file" "$(printf '%s' "$jq_/web/app/(auth)/m.test.js" | grep -cE 'web/app/\(auth\)/m.test.js')" "1"
sed -i.o 's/jest/vitest/g' "$jq_/package.json"; rm -f "$jq_/package.json.o"
check "js_test_cmds: vitest gets the name as it is" "$(runq "$jq_" "$(red_cmd "$jq_" 'web/app/(auth)/m.test.js')" | args | tail -n 1)" 'web/app/(auth)/m.test.js'
check "js_test_cmds: a name with a command in it runs none" "$(runq "$jq_" "$(red_cmd "$jq_" 'a;touch pwn3.test.js' '$(touch pwn4).test.js')" | args | tail -n 2)" "$(printf '%s\n' 'a;touch pwn3.test.js' '$(touch pwn4).test.js')"
check "js_test_cmds: that left no file" "$(pwned "$jq_")" "0"
# The runner is read from the test script, not the whole package.json (eslint-plugin-jest is no jest).
nj="$TMP/nj"; mkdir -p "$nj/web/app/(auth)" "$nj/web/app/[id]"; printf '{"scripts":{"test":"node --test"},"devDependencies":{"eslint-plugin-jest":"1"}}\n' > "$nj/package.json"
: > "$nj/web/app/(auth)/m.test.js"; : > "$nj/web/app/[id]/m.test.js"
check "js_regex_names: node --test with eslint-plugin-jest keeps the name as it is" "$(js_regex_names "$nj" . 'web/app/(auth)/m.test.js')" 'web/app/(auth)/m.test.js'
check "js_regex_names: node --test reads [ as a glob, so it is written ?" "$(js_regex_names "$nj" . 'web/app/[id]/m.test.js')" 'web/app/?id]/m.test.js'
vt="$TMP/vt"; mkdir -p "$vt"; printf '{"scripts":{"test":"vitest run --testTimeout=5000"}}\n' > "$vt/package.json"
check "js_regex_names: vitest with --testTimeout keeps the name as it is" "$(js_regex_names "$vt" . 'web/app/[id]/m.test.js')" 'web/app/[id]/m.test.js'
if command -v node >/dev/null 2>&1; then
  printf "require('node:test').test('x',()=>{})\n" > "$nj/web/app/[id]/m.test.js"
  out="$(cd "$nj" && PATH="$PATH" /bin/bash -c "$(red_cmd "$nj" 'web/app/[id]/m.test.js' | sed 's/^.*&& npm test/npm test/;s/npm test -s --/node --test/')" 2>&1)"
  has "node --test: a bracket folder runs with the real node" "$out" "pass 1"
fi
# Python with a bracket in the path has no runner (pytest refuses it); old pnpm takes no name with $ or a backtick.
check "test_group: a bracket in a Python test's path has none" "$(test_group "$pq" 'v[1]/test_4.py')" "none"
pp="$TMP/pp"; mkdir -p "$pp"; printf '{"scripts":{"test":"vitest"}}\n' > "$pp/package.json"; : > "$pp/pnpm-lock.yaml"
check "test_group: pnpm and a \$ in the name has none" "$(test_group "$pp" 'app/$id.test.ts')" "none"
check "test_group: pnpm and a backtick in the name has none" "$(test_group "$pp" 'app/a`b.test.ts')" "none"
check "test_group: pnpm and a plain name is js" "$(test_group "$pp" 'app/a (b).test.ts')" "js"
rm "$pp/pnpm-lock.yaml"; : > "$pp/package-lock.json"
check "test_group: npm and a \$ in the name is js" "$(test_group "$pp" 'app/$id.test.ts')" "js"
# A folder with a leading dash or ~ is one word for cd.
check "node_test_cmd: a package folder with a leading dash gets ./ in cd" "$(node_test_cmd "$pp" -w a.test.ts | grep -o 'cd [^ ]*' | head -1)" "cd ./-w"
# A $ or a backtick in the only changed file's name under pnpm: no runner, alone too; nothing of the name runs.
rm -f "$pp/package-lock.json"; : > "$pp/pnpm-lock.yaml"
check "red_cmd: pnpm and a lone \$ name: no command" "$(red_cmd "$pp" 'a$b.test.ts' 2>&1; echo "st=$?")" "st=1"
check "test_cmd: and no command from it either" "$(test_cmd "$pp" 'a$b.test.ts' 'c.test.ts' 2>&1; echo "st=$?")" "st=1"
check "red_cmd: next to another file the name is not in the command" "$(red_cmd "$pp" 'a`b.test.ts' c.test.ts | grep -c 'a`b' || true)" "0"
check "red_norun: and it is named" "$(red_norun "$pp" 'a`b.test.ts' c.test.ts)" 'a`b.test.ts'
check "red_none: also alone" "$(red_none "$pp" 'a`b.test.ts')" 'a`b.test.ts'
# A test script that only calls another script of the package: one step is followed, not more.
js_pk() { rm -f "$pp/pnpm-lock.yaml"; printf '%s\n' "$1" > "$pp/package.json"; }
js_pk '{"scripts":{"test":"npm run unit","unit":"jest"}}'
check "js_script: npm run unit is followed" "$(js_script "$pp" .)" "jest"
check "  so jest's names are escaped" "$(js_regex_names "$pp" . 'a+b.test.js')" 'a\+b.test.js'
js_pk '{"scripts":{"test":"pnpm -s unit","unit":"yarn inner","inner":"jest"}}'
check "js_script: only one step: the script it reaches is not read" "$(js_script "$pp" .)" "yarn inner"
js_pk '{"scripts":{"test":"yarn run unit"}}'
check "js_script: a script that is not there stays as it is" "$(js_script "$pp" .)" "yarn run unit"
js_pk '{"scripts":{"test":"npm run unit -- --x","unit":"jest"}}'
check "js_script: extra arguments are not followed" "$(js_script "$pp" .)" "npm run unit -- --x"
# node --test reads a name with a leading dash as its own option, even as ./-d.test.js: no runner.
js_pk '{"scripts":{"test":"node --test"}}'
check "test_group: node --test and a leading dash has none" "$(test_group "$pp" -d.test.js)" "none"
check "  also under a package folder" "$(mkdir -p "$pp/w"; cp "$pp/package.json" "$pp/w/"; test_group "$pp" w/-d.test.js)" "none"
check "node_test_cmd: it is refused" "$(node_test_cmd "$pp" . -d.test.js; echo "st=$?")" "st=1"
check "test_group: a name with a dash inside is js" "$(test_group "$pp" a-d.test.js)" "js"
js_pk '{"scripts":{"test":"jest"}}'
check "test_group: jest and a leading dash is js" "$(test_group "$pp" -d.test.js)" "js"
rm -rf "$pp/w"
# Mixed: the groups each keep their names.
mx="$TMP/mx"; mkdir -p "$mx/pkg" "$mx/.venv/bin" "$mx/web"; : > "$mx/.venv/bin/activate"; printf 'module m\n' > "$mx/go.mod"; printf '[project]\nname="p"\n' > "$mx/pyproject.toml"
printf '{"scripts":{"test":"jest"},"devDependencies":{"jest":"1"}}\n' > "$mx/web/package.json"
printf 'package pkg\nfunc TestA(t *testing.T){}\n' > "$mx/pkg/a b_test.go"
check "red_cmd: Go, Python and JS names with spaces and parentheses run together" "$(runq "$mx" "$(red_cmd "$mx" 'pkg/a b_test.go' 't (1)/test_p.py' 'web/(g)/a b.test.js')" | args | grep -e 'a b' -e '(1)' -e '(g)' | tr '\n' '|')" \
  't (1)/test_p.py|\(g\)/a b.test.js|'
check "red_cmd: the command reads with /bin/bash" "$(/bin/bash -n -c "$(red_cmd "$mx" 'pkg/a b_test.go' 't (1)/test_p.py' 'web/(g)/a b.test.js')" 2>&1; echo "st=$?")" "st=0"
showargs() { shift; printf '%s|' "$@"; }
check "lines_run: a list becomes one argument per line, none for a blank one" "$(lines_run showargs x 'a b
c(d)

-e')" "a b|c(d)|-e|"

# --- red_tree: the base tree holds the change's tests and the fixtures it adds (eval2 datafile) ---
r="$(repo)"; rb="$(git -C "$r" rev-parse HEAD)"; mkdir -p "$r/tests/data" "$r/tests/__snapshots__"
echo 'a and b' > "$r/tests/data/pair.txt"; echo snap > "$r/tests/__snapshots__/x.snap"
printf 'def test_b():\n    assert open("tests/data/pair.txt").read()\n' > "$r/tests/test_b.py"
printf 'def g(): return 2\n' > "$r/pkg/new.py"; echo 'x = 1' >> "$r/pyproject.toml"; echo data >> "$r/pkg/code.txt"
printf 'import pytest\n@pytest.fixture\ndef want():\n    return 2\n' > "$r/tests/conftest.py"; printf 'def h(): return 1\n' > "$r/tests/helpers.py"
git -C "$r" add -A; rt="$(git -C "$r" write-tree)"; git -C "$r" reset -q
rd="$TMP/redtree"; mkdir -p "$rd"; red_tree "$r" "$rb" "$rt" "$rd" "$(changed_tests "$r" "$rb" "$rt")"
check "red_tree: the new test and the fixtures it adds are there" \
  "$(cd "$rd" && for f in tests/test_b.py tests/data/pair.txt tests/__snapshots__/x.snap; do [ -f "$f" ] && printf '%s ' "$f"; done)" \
  "tests/test_b.py tests/data/pair.txt tests/__snapshots__/x.snap "
check "red_tree: test infrastructure goes too: a new conftest.py and test helper (eval3 fp-conftest)" \
  "$(cd "$rd" && for f in tests/conftest.py tests/helpers.py; do [ -f "$f" ] && printf '%s ' "$f"; done)" "tests/conftest.py tests/helpers.py "
check "red_tree: new code, changed data and build files stay as on base" \
  "$(cd "$rd" && [ ! -e pkg/new.py ] || echo pkg/new.py; grep -c '^x = 1' pyproject.toml; cat pkg/code.txt)" "0
code"

# --- red_on_base: the box's JUnit report is not followed through a link (sec4) --------------------
lr="$TMP/redlink"; mkdir -p "$lr/run"; echo secret > "$TMP/host-file"
r="$(repo)"; rb="$(git -C "$r" rev-parse HEAD)"; printf 'def test_b():\n    assert 0\n' > "$r/tests/test_b.py"
git -C "$r" add -A; rt="$(git -C "$r" write-tree)"; git -C "$r" reset -q
out="$( GATE_TIMEOUT=60
        box() { local d="$2"; mkdir -p "$d/.tp-red"; ln -s "$TMP/host-file" "$d/.tp-red/junit.xml"; echo '1 failed' >&2; return 1; }
        red_on_base "$r" "$rb" "$rt" "$lr/run" none 2>&1)"
check "red_on_base: a link left as the JUnit report is not copied" "$([ -e "$lr/run/redbase-junit.xml" ] && echo copied || echo no)" no
has "red_on_base: and says so" "$out" "left a link as its JUnit report"

# --- red_on_base: a run that passes says "green" only when a test ran ----------------------------
passed() {  # passed <log line> [<junit>]: red_on_base's word for a run on base that exits 0 with them
  ( GATE_TIMEOUT=60; P_LOG="$1" P_JUNIT="${2:-}"
    box() { printf '%s\n' "$P_LOG"; [ -z "$P_JUNIT" ] || { mkdir -p "$2/.tp-red"; printf '%s' "$P_JUNIT" > "$2/.tp-red/junit.xml"; }; }
    red_on_base "$r" "$rb" "$rt" "$lr/run" none )
}
noruns() {  # noruns <test files...>: red_on_base's word when no runner takes any of them
  local f; for f in "$@"; do mkdir -p "$r/$(dirname "$f")"; echo 'class T {}' > "$r/$f"; done
  git -C "$r" add -A; local t; t="$(git -C "$r" write-tree)"; git -C "$r" reset -q
  ( GATE_TIMEOUT=60
    # shellcheck disable=SC2329  # called by red_on_base
    red_cmd() { return 1; }; red_on_base "$r" "$rb" "$t" "$lr/run" none ); for f in "$@"; do rm -f "$r/$f"; done
}
check "red_on_base: no runner for one file names it once" "$(noruns FooTest.java)" "unknown (no runner for: FooTest.java)"
check "  for two files, each once" "$(noruns FooTest.java BarTest.java)" "unknown (no runner for: BarTest.java FooTest.java)"
check "  a change with no test file is none" "$(red_on_base "$r" "$rb" "$rb^{tree}" "$lr/run" none)" "none"
nothing="unknown (none of the changed tests ran there: each was skipped, or left out by a build tag)"
check "red_on_base: Go tests behind a build tag did not run (todo-kafka T-012)" \
  "$(passed '{"Action":"output","Package":"m/a","Output":"testing: warning: no tests to run\n"}
{"Action":"pass","Package":"m/a","Elapsed":0.003}')" "$nothing"
check "red_on_base: a Go test that only skipped did not run" \
  "$(passed '{"Action":"skip","Package":"m/a","Test":"TestDB","Elapsed":0}
{"Action":"pass","Package":"m/a","Elapsed":0.003}')" "$nothing"
check "red_on_base: a Go test that passed is green" "$(passed '{"Action":"pass","Package":"m/a","Test":"TestB","Elapsed":0}')" green
check "red_on_base: pytest skipped every test" \
  "$(passed '2 skipped' '<testsuite><testcase name="a"><skipped message="no db"/></testcase><testcase name="b"><skipped message="no db"/></testcase></testsuite>')" "$nothing"
check "red_on_base: pytest ran one of two" \
  "$(passed '1 passed, 1 skipped' '<testsuite><testcase name="a"/><testcase name="b"><skipped message="no db"/></testcase></testsuite>')" green
check "red_on_base: Go tests passed though pytest skipped its own" \
  "$(passed '{"Action":"pass","Package":"m/a","Test":"TestB","Elapsed":0}' '<testsuite><testcase name="a"><skipped message="no db"/></testcase></testsuite>')" green
check "red_on_base: a runner with no report of its tests stays green" "$(passed 'Tests:       2 passed, 2 total')" green

# --- red_judge: what a failed run on base means (logs as the box writes them) -----------------
j="$TMP/judge"; git init -q "$j"
printf 'package m\nfunc Old() int { return 1 }\n' > "$j/m.go"; printf 'x = 1\n' > "$j/p.py"
git -C "$j" add -A; git -C "$j" commit -qm base; jb="$(git -C "$j" rev-parse HEAD)"
printf 'package m\nfunc Old() int { return 1 }\nfunc (s *S) New() int { return 42 }\n' > "$j/m.go"
printf 'x = 1\ndef subfactorial(n):\n    return n\n' > "$j/p.py"; mkdir -p "$j/pkg"; : > "$j/pkg/newmod.py"
printf 'package m\nfunc TestNew(t *testing.T){}\n' > "$j/m_test.go"
mkdir -p "$j/web/lib"; printf 'class MergeStrategy {\n  static concat(a, b) {\n    return [...a, ...b]\n  }\n}\nexport function newFn() {}\n' > "$j/web/merge.js"; : > "$j/web/lib/newmod.js"
git -C "$j" add -A; jt="$(git -C "$j" write-tree)"
judge() { printf '%b' "$1" > "$TMP/log"; rm -f "$TMP/junit"; [ -z "${2:-}" ] || printf '%s' "$2" > "$TMP/junit"; red_judge "$TMP/log" "$TMP/junit" "$j" "$jb" "$jt"; }
check "red_judge: a Go test fails (-json)" \
  "$(judge '{"Action":"fail","Package":"ex.com/m","Test":"TestNew","Elapsed":0}\n')" red
check "red_judge: a Go test fails (text)" "$(judge '--- FAIL: TestNew (0.00s)\nFAIL\n')" red
check "red_judge: Go fails to build for a name the change adds" \
  "$(judge '{"Action":"build-output","Output":"./m_test.go:3:33: undefined: New\\n"}\n{"Action":"fail","Package":"ex.com/m","FailedBuild":"x"}\n')" "red (new API)"
check "red_judge: a qualified name the change adds" "$(judge './x_test.go:3:9: undefined: m.New\n')" "red (new API)"
check "red_judge: Go fails to build for a name the change does not add" \
  "$(judge './m_test.go:3:33: undefined: Nope\nFAIL\tex.com/m [build failed]\n')" "unknown (no test failed: a build or environment error)"
check "red_judge: one name added, one not: not judged" \
  "$(judge './m_test.go:3:33: undefined: New\n./m_test.go:4:3: undefined: Nope\n')" "unknown (no test failed: a build or environment error)"
# A signature the change alters: the tests call it as it is now, so they cannot build on base (approval-gate T-015).
wrongtype='cannot use cs (variable of type *lost) as Store value in argument to env: *lost does not implement Store'
for m in './m_test.go:3:67: too many arguments in call to s.New' './m_test.go:3:67: not enough arguments in call to New' \
    "./m_test.go:3:21: $wrongtype (wrong type for method New)" "./m_test.go:3:21: $wrongtype (missing method New)" \
    './m_test.go:3:9: assignment mismatch: 2 variables but s.New returns 1 value'; do
  check "red_judge: Go, a signature the change alters: ${m#*: }" "$(judge "$m\n")" "red (new API)"
  check "red_judge: Go, a signature it leaves alone: ${m#*: }" "$(judge "${m/New/Old}\n")" "unknown (no test failed: a build or environment error)"
done
check "red_judge: Go, one signature altered, one not: not judged" \
  "$(judge './m_test.go:3:9: too many arguments in call to s.New\n./m_test.go:4:9: too many arguments in call to Old\n')" "unknown (no test failed: a build or environment error)"
# Go iota constants and struct fields the change adds (issue #164).
k="$TMP/judge-iota"; git init -q "$k"
printf 'package m\n\nconst (\n\tFirst = iota\n)\n\ntype Opt struct {\n\tOld int\n}\n\nfunc Use() {\n\tf(\n\t\tOld,\n\t)\n}\n' > "$k/m.go"
git -C "$k" add -A; git -C "$k" commit -qm base; kb="$(git -C "$k" rev-parse HEAD)"
printf 'package m\n\nconst (\n\tFirst = iota\n\tSecond\n\tThird // after\n\tFourth, Fifth\n)\n\ntype Opt struct {\n\tOld int\n\tLimit int\n}\n\nfunc Use() {\n\tf(\n\t\tOld,\n\t\tArg,\n\t)\n}\n' > "$k/m.go"
printf 'package m\nfunc TestX(t *testing.T){}\n' > "$k/m_test.go"
git -C "$k" add -A; kt="$(git -C "$k" write-tree)"
judgek() { printf '%b' "$1" > "$TMP/log"; rm -f "$TMP/junit"; red_judge "$TMP/log" "$TMP/junit" "$k" "$kb" "$kt"; }
unk="unknown (no test failed: a build or environment error)"
check "red_judge: Go, an iota constant alone on its line" "$(judgek './m_test.go:3:9: undefined: Second\n')" "red (new API)"
check "red_judge: Go, a constant with a comment, and a pair on one line" \
  "$(judgek './m_test.go:3:9: undefined: Third\n./m_test.go:4:9: undefined: Fourth\n./m_test.go:5:9: undefined: Fifth\n')" "red (new API)"
check "red_judge: Go, a name alone on a line outside a const block" "$(judgek './m_test.go:3:9: undefined: Arg\n')" "$unk"
check "red_judge: Go, a name alone in a block, not the change's" "$(judgek './m_test.go:3:9: undefined: Old\n')" "$unk"
check "red_judge: Go, a struct field the change adds" "$(judgek './m_test.go:3:9: unknown field Limit in struct literal of type Opt\n')" "red (new API)"
check "red_judge: Go, a struct field nobody adds" "$(judgek './m_test.go:3:9: unknown field Nope in struct literal of type Opt\n')" "$unk"
check "red_judge: Go, a name nobody defines" "$(judgek './m_test.go:3:9: undefined: Sixth\n')" "$unk"
# More Go forms: several names on a line, embedded types, channels, CRLF constants, var blocks.
f="$TMP/judge-forms"; git init -q "$f"
printf 'package m\n\ntype Opt struct {\n\tOld int\n}\n\nvar (\n\tV = 1\n)\n\nconst (\n\tC = iota\n)\n' > "$f/m.go"
git -C "$f" add -A; git -C "$f" commit -qm base; fb="$(git -C "$f" rev-parse HEAD)"
printf 'package m\n\ntype Opt struct {\n\tOld int\n\tA, B int\n\tBase\n\t*Ptr\n\tpkg.Qual // note\n\tIn <-chan int\n\tFn func(\n\t\tInner,\n\t)\n}\n\nvar (\n\tV = 1\n\tD, E = 4, 5\n\tL = []int{\n\t\tElem,\n\t}\n)\n\nfunc Use() {\n\tf(\n\t\tArg,\n\t)\n}\n' > "$f/m.go"
printf 'package m\r\n\r\nconst (\r\n\tC = iota\r\n\tCrlf\r\n)\r\n' > "$f/c.go"
printf 'package m\nfunc TestX(t *testing.T){}\n' > "$f/m_test.go"
git -C "$f" add -A; ft="$(git -C "$f" write-tree)"
judgef() { printf '%b' "$1" > "$TMP/log"; rm -f "$TMP/junit"; red_judge "$TMP/log" "$TMP/junit" "$f" "$fb" "$ft"; }
for n in A B Base Ptr Qual In D E Crlf; do
  check "red_judge: Go, $n added by the change" "$(judgef "./m_test.go:3:9: undefined: $n\n")" "red (new API)"
done
for n in Zed Arg Elem Inner Old; do
  check "red_judge: Go, $n is no definition the change adds" "$(judgef "./m_test.go:3:9: undefined: $n\n")" "$unk"
done
# Brackets in strings, runes and comments, embedded generics, and a func field's parameters.
g="$TMP/judge-lex"; git init -q "$g"
printf 'package m\n\nconst (\n\tZero = iota\n)\n' > "$g/m.go"
git -C "$g" add -A; git -C "$g" commit -qm base; gb="$(git -C "$g" rev-parse HEAD)"
printf 'package m\n\nconst (\n\tZero = iota\n\tOpen = "("\n\tQuo = "a\\"}"\n\tRune = '"'"'}'"'"'\n\tNext\n)\n\ntype S struct {\n\t/* see { */\n\tBase[T]\n\t*Gen[int]\n\tFn func(ctx X, req Y)\n\t/* a {\n\tHidden\n\t*/\n\tShown int\n}\n\nconst (\n\tLater = iota\n\tLater2\n)\n\nvar (\n\tV = "}"\n\tV2 = 1\n)\n' > "$g/m.go"
printf 'package m\nfunc TestX(t *testing.T){}\n' > "$g/m_test.go"
git -C "$g" add -A; gt="$(git -C "$g" write-tree)"
judgeg() { printf '%b' "$1" > "$TMP/log"; rm -f "$TMP/junit"; red_judge "$TMP/log" "$TMP/junit" "$g" "$gb" "$gt"; }
for n in Open Quo Rune Next Base Gen Fn Shown Later Later2 V V2; do
  check "red_judge: Go, $n added, brackets in literals and comments" "$(judgeg "./m_test.go:3:9: undefined: $n\n")" "red (new API)"
done
for n in req ctx Hidden; do
  check "red_judge: Go, $n is no field the change adds" "$(judgeg "./m_test.go:3:9: undefined: $n\n")" "$unk"
done
# Raw strings: one that closes a block's bracket, one holding /*, one over lines with brackets; and a long line.
h="$TMP/judge-raw"; git init -q "$h"
printf 'package m\n\nconst (\n\tZero = iota\n)\n' > "$h/m.go"
git -C "$h" add -A; git -C "$h" commit -qm base; hb="$(git -C "$h" rev-parse HEAD)"
{ printf 'package m\n\nvar (\n\tre = regexp.MustCompile(`a)`)\n)\n\nconst (\n\tZero = iota\n\tAfterVar\n)\n\nvar (\n\tdoc = `x /* y\n\tz`\n)\n\nconst (\n\tAfterDoc = iota\n)\n\nconst (\n\tBefore = iota\n\ttxt = `{\n\t(\n\t`\n\tAfterTxt\n)\n\nconst Long = "'; head -c 20000 /dev/zero | tr '\0' x; printf '"\n'; } > "$h/m.go"
printf 'package m\nfunc TestX(t *testing.T){}\n' > "$h/m_test.go"
git -C "$h" add -A; ht="$(git -C "$h" write-tree)"
judgeh() { printf '%b' "$1" > "$TMP/log"; rm -f "$TMP/junit"; red_judge "$TMP/log" "$TMP/junit" "$h" "$hb" "$ht"; }
for n in AfterVar AfterDoc AfterTxt; do
  check "red_judge: Go, $n added after a raw string" "$(judgeh "./m_test.go:3:9: undefined: $n\n")" "red (new API)"
done
check "red_judge: a nested module run from the root" \
  "$(judge 'main module (ex.com/root) does not contain package ex.com/root/sub/pkg\nFAIL\n')" "unknown (no test failed: a build or environment error)"
check "red_judge: a pytest assertion" \
  "$(judge 'F\n1 failed\n' '<testsuite><testcase name="t"><failure message="AssertionError: assert 1 == 2">x</failure></testcase></testsuite>')" red
check "red_judge: Python lacks a function the change adds" \
  "$(judge "E   AttributeError: module 'm' has no attribute 'subfactorial'\n" '<testsuite><testcase name="t"><failure message="AttributeError">x</failure></testcase></testsuite>')" "red (new API)"
check "red_judge: Python cannot import it" \
  "$(judge "E   ImportError: cannot import name 'subfactorial' from 'm'\n1 error\n" '<testsuite><testcase name="tests.x"><error message="collection failure">x</error></testcase></testsuite>')" "red (new API)"
check "red_judge: Python lacks a module the change adds" "$(judge "E   ModuleNotFoundError: No module named 'pkg.newmod'\n")" "red (new API)"
check "red_judge: no pytest in the box" "$(judge '/work/.venv/bin/python: No module named pytest\n')" "unknown (no test failed: a build or environment error)"
check "red_judge: a missing third-party module" "$(judge "E   ModuleNotFoundError: No module named 'numpy'\n" '<testsuite><testcase name="tests.x"><error message="collection failure">x</error></testcase></testsuite>')" "unknown (no test failed: a build or environment error)"
check "red_judge: a jest failure" "$(judge 'Tests:       1 failed, 2 passed, 3 total\n')" red
check "red_judge: ava's summary, one test (p-limit, round 11)" "$(judge '  Difference (- actual, + expected):\n\n  - undefined\n  + 2\n\n  ─\n\n  1 test failed\n')" red
check "red_judge: ava's summary, several" "$(judge '  2 tests failed\n  1 known failure\n')" red
check "red_judge: node:test's summary" "$(judge '✖ a (1ms)\nℹ tests 1\nℹ pass 0\nℹ fail 1\n')" red
check "red_judge: node:test's TAP" "$(judge 'TAP version 13\nnot ok 1 - a\n# pass 0\n# fail 1\n')" red
check "red_judge: jest, a method the change adds is not a function (ops4)" \
  "$(judge 'TypeError: MergeStrategy.concat is not a function\nTests:       1 failed, 2 passed, 3 total\n')" "red (new API)"
check "red_judge: babel's (0 , _x.newFn) is not a function" "$(judge 'TypeError: (0 , _merge.newFn) is not a function\n1 failing\n')" "red (new API)"
check "red_judge: X is not defined, X added" "$(judge 'ReferenceError: newFn is not defined\n# fail 1\n')" "red (new API)"
check "red_judge: ESM missing export the change adds" \
  "$(judge "SyntaxError: The requested module './merge.js' does not provide an export named 'newFn'\n# fail 1\n")" "red (new API)"
check "red_judge: Cannot find module of a file the change adds" \
  "$(judge "Cannot find module '../lib/newmod' from 'web/x.test.js'\nTests:       1 failed, 1 total\n")" "red (new API)"
check "red_judge: X is not a function, X not added" "$(judge 'TypeError: old.thing is not a function\nTests:       1 failed, 1 total\n')" red
check "red_judge: Cannot find a package" "$(judge "Cannot find module 'lodash' from 'web/x.test.js'\nTests:       1 failed, 1 total\n")" red
# vitest colours its summary even in the box (eval6/ops6: read as unknown).
check "red_judge: vitest's coloured summary" "$(judge '\033[2m Test Files \033[22m \033[1m\033[31m1 failed\033[39m\033[22m\033[90m (1)\033[39m\n\033[2m      Tests \033[22m \033[1m\033[31m1 failed\033[39m\033[22m\033[90m (1)\033[39m\n')" red
check "red_judge: leaves no copy of the log behind" "$([ -e "$TMP/log.plain" ] && echo left)" ""
check "red_judge: a package's types missing in a build step do not hide the new name (ops4 rewrite)" \
  "$(judge "dist/esm/index.js(14,22): error TS2307: Cannot find module '@eslint/core' or its corresponding type declarations.\n  3 failing\n     TypeError: MergeStrategy.concat is not a function\n")" "red (new API)"
check "red_judge: npm failing with no test result" "$(judge 'npm error code EUSAGE\n# fail 0\n')" "unknown (no test failed: a build or environment error)"

# --- red_verdict and red_note: what each result does to the ticket and the PR ------------------
RED_ON_BASE=warn
check "red_verdict: red (new API) is ok"       "$(red_verdict "red (new API)" feature)" ok
check "red_verdict: unknown blocks in block mode"  "$(RED_ON_BASE=block; red_verdict "unknown (no test command)" bug)" block
check "red_verdict: green warns on a feature"  "$(red_verdict green feature)" warn
check "red_verdict: green blocks in block mode" "$(RED_ON_BASE=block; red_verdict green bug)" block
check "red_note: red says nothing"             "$(red_note red feature)$(red_note "red (new API)" feature)" ""
has "a missing API alone does not prove a bug" "$(red_note "red (new API)" bug)" "failing assertion"
check "bug with only new API evidence blocks" "$(RED_ON_BASE=block; red_verdict "red (new API)" bug)" block
check "partial coverage warns" "$(red_verdict "red (no runner for: tests/check.sh)" feature)" warn
has   "red_note: unknown gets a line, with why" "$(red_note "unknown (no test command)" feature)" "Red on base was not judged (no test command)"
has   "red_note: green keeps its line"         "$(red_note green feature)" "also pass on the base commit"
has   "red_note: no test file keeps its line"  "$(red_note none bug)" "No test file changed for this bug ticket"
check "red_note: a chore is not judged"        "$(red_note green chore)$(red_note "unknown (x)" chore)" ""
has   "red_note: off is named on the PR"       "$(RED_ON_BASE=off; red_note red feature)" "TP_RED_ON_BASE=off"
check "red_note: off, a chore still says nothing" "$(RED_ON_BASE=off; red_note green chore)" ""

# --- red_result: which group ran nothing, which file had no runner (T-114) -----------------------
rl="$TMP/rlog"; rj="$TMP/rjunit"; rm -f "$rj"
M='::tp-red::'
printf '%s group go\n{"Action":"pass","Test":"TestA"}\n%s group py\n1 passed\n' "$M" "$M" > "$rl"
printf '<testsuite><testcase name="a"/></testsuite>' > "$rj"
check "red_result: every group ran: green" "$(red_result 0 "$rl" "$rj" x x x)" "green"
printf '%s group go\n{"Action":"skip","Test":"TestA"}\n%s group py\n1 passed\n' "$M" "$M" > "$rl"
has   "red_result: Go ran nothing: unknown naming Go" "$(red_result 0 "$rl" "$rj" x x x)" "unknown (the Go tests ran nothing there"
printf '%s group go\n{"Action":"pass","Test":"TestA"}\n%s group py\n1 skipped\n' "$M" "$M" > "$rl"
printf '<testsuite><testcase name="a"><skipped/></testcase></testsuite>' > "$rj"
has   "red_result: Python ran nothing: unknown naming Python" "$(red_result 0 "$rl" "$rj" x x x)" "unknown (the Python tests ran nothing there"
printf '%s group py\n1 passed\n%s group js\nok\n' "$M" "$M" > "$rl"; printf '<testsuite><testcase name="a"/></testsuite>' > "$rj"
check "red_result: green with a file no runner took is unknown" "$(red_result 0 "$rl" "$rj" x x x A.java)" "unknown (no runner for: A.java; the others pass on base)"
printf '%s group js\nTests: 1 failed\n' "$M" > "$rl"; rm -f "$rj"
check "red_result: red names the files no runner took" "$(red_result 1 "$rl" "$rj" "$TMP/tc" HEAD HEAD "A.java B.rs")" "red (no runner for: A.java B.rs)"
printf 'build failed\n' > "$rl"
check "red_result: unknown for another reason names them too" "$(red_result 1 "$rl" "$rj" "$TMP/tc" HEAD HEAD A.java)" "unknown (no test failed: a build or environment error; no runner for: A.java)"
printf '%s group js\nTests: 1 failed\n::tp-red:: no runner: @evil fixes #1\n' "$M" > "$rl"
check "red_result: a printed 'no runner' line is never read" "$(red_result 1 "$rl" "$rj" "$TMP/tc" HEAD HEAD)" "red"
pyj="$TMP/pyj"; rm -rf "$pyj"; mkdir -p "$pyj/web" "$pyj/tests"; printf '[project]\nname="p"\nversion="0"\n' > "$pyj/pyproject.toml"; echo '{"scripts":{"test":"jest"}}' > "$pyj/web/package.json"
nn="$(red_cmd "$pyj" tests/test_p.py web/a.test.ts)"
has   "red_cmd: a newline comes before each marker" "$nn" "echo; echo '::tp-red:: group py'"
has   "red_cmd: and before the JS one" "$nn" "echo; echo '::tp-red:: group js'"
# the marker lands at a line start even when a test's output ends without a newline
(printf 'ok'; echo; echo '::tp-red:: group js') > "$rl"; printf 'ok' | cat - <(bash -c "echo; echo '::tp-red:: group js'") > "$rl"
check "red_cmd: the marker after output with no newline is read" "$(grep -cx '::tp-red:: group js' "$rl")" "1"
# the files no runner takes are worked out on the host
check "red_norun: names them when others have a runner" "$(red_norun "$pyj" tests/test_p.py src/test/java/x/FooTest.java)" "src/test/java/x/FooTest.java"
check "red_norun: only such files: nothing" "$(red_norun "$pyj" src/test/java/x/FooTest.java)" ""
check "red_norun: all have a runner: nothing" "$(red_norun "$pyj" tests/test_p.py)" ""

# --- JS: the nearest package.json with a test script (T-114 review 1) ----------------------------
jp="$TMP/jp"; rm -rf "$jp"; mkdir -p "$jp/packages/b" "$jp/test" "$jp/pkgs/c"
echo '{"scripts":{"test":"node --test"}}' > "$jp/package.json"; echo '{"name":"b"}' > "$jp/packages/b/package.json"
echo '{"type":"commonjs"}' > "$jp/test/package.json"; echo '{"scripts":{"test":"jest"}}' > "$jp/pkgs/c/package.json"
check "js_pkg: a nested package.json with no test script is skipped" "$(js_pkg "$jp" packages/b/m.test.js)" "."
check "js_pkg: a test folder's {type} package.json is skipped" "$(js_pkg "$jp" test/a.test.js)" "."
check "js_pkg: the nearest one with a test script" "$(js_pkg "$jp" pkgs/c/src/a.test.js)" "pkgs/c"
check "test_cmd: red runs the root's script for a package with none" "$(red_cmd "$jp" packages/b/m.test.js)" "$(node_test_cmd "$jp" . packages/b/m.test.js)"
rm "$jp/package.json"
check "js_pkg: no test script anywhere and no root package.json: none" "$(js_pkg "$jp" packages/b/m.test.js; echo "st=$?")" "st=1"
echo '{}' > "$jp/package.json"
check "js_pkg: no test script anywhere: the root, as before" "$(js_pkg "$jp" packages/b/m.test.js)" "."
mkdir -p "$jp/packages/d"; echo '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' > "$jp/packages/d/package.json"
echo '{"scripts":{"test":"node --test"}}' > "$jp/package.json"
check "js_pkg: npm init's placeholder script is skipped like a missing one" "$(js_pkg "$jp" packages/d/m.test.js)" "."
check "red_cmd: a placeholder script runs the root's, so a failing test is red" "$(red_cmd "$jp" packages/d/m.test.js)" "$(node_test_cmd "$jp" . packages/d/m.test.js)"
# A Python repo's root package.json is no fallback: nothing there runs the test.
jy="$TMP/jy"; rm -rf "$jy"; mkdir -p "$jy/tests"; printf '[project]\nname="p"\nversion="0"\n' > "$jy/pyproject.toml"
echo '{"name":"r"}' > "$jy/package.json"; : > "$jy/pnpm-lock.yaml"
check "js_pkg: a Python repo's root package.json is no fallback" "$(js_pkg "$jy" a.test.js; echo "st=$?")" "st=1"
check "test_group: JS in a Python repo with no test script has no runner" "$(test_group "$jy" a.test.js)" "none"
check "red_norun: JS with no runner next to Python is named" "$(red_norun "$jy" tests/test_f.py a.test.js)" "a.test.js"

# --- red_ran_nothing: JS summaries (T-114 review 5) -----------------------------------------------
jl="$TMP/jlog"
ran() { printf '%b' "$1" > "$jl"; red_ran_nothing "$jl" "" && echo nothing || echo ran; }
check "red_ran_nothing: node:test, every test skipped" "$(ran 'ℹ tests 1\nℹ pass 0\nℹ fail 0\nℹ skipped 1\n')" nothing
check "red_ran_nothing: node:test passed" "$(ran 'ℹ tests 1\nℹ pass 1\nℹ fail 0\n')" ran
check "red_ran_nothing: TAP, nothing passed" "$(ran '# tests 1\n# pass 0\n# skip 1\n')" nothing
check "red_ran_nothing: jest, only skipped" "$(ran 'Tests:       1 skipped, 1 total\n')" nothing
check "red_ran_nothing: jest, one passed" "$(ran 'Tests:       1 skipped, 1 passed, 2 total\n')" ran
check "red_ran_nothing: vitest, only skipped (colours too)" "$(ran '\033[1m Tests \033[22m 1 skipped (1)\n')" nothing
check "red_ran_nothing: vitest, one passed" "$(ran ' Tests  1 passed | 1 skipped (2)\n')" ran
check "red_ran_nothing: a runner with no known summary stays as it was" "$(ran 'ok\n')" ran

printf 'ok\n' > "$rl"
check "red_result: no markers, a passing run is green as before" "$(red_result 0 "$rl" "$rj" x x x)" "green"
printf '{"Action":"skip","Test":"TestA"}\n' > "$rl"
has   "red_result: no markers: nothing ran as before" "$(red_result 0 "$rl" "$rj" x x x)" "unknown (none of the changed tests ran there"
printf 'Tests: 1 failed\n' > "$rl"
check "red_result: no markers, red is plain red" "$(red_result 1 "$rl" "$rj" "$TMP/tc" HEAD HEAD)" "red"

# --- red_confirm: the same named test fails on the base and passes with the change (#265) ------------
# A box that runs the command here, for repos whose tests need bash alone. The base and the change are
# commits of one repo; confirm prints red on base's word, then red_confirm's when that was a red.
here_box() {
  local d="$2" h="$3"; shift 5; while [ "$1" != -- ]; do shift; done; shift
  ( cd "$d" && HOME="$h" "$@" )
}
confirm() (  # confirm <repo> <run>
  box() { here_box "$@"; }; mkdir -p "$2"; b="$(git -C "$1" rev-parse HEAD)"; git -C "$1" add -A; t="$(git -C "$1" write-tree)"
  w="$(red_on_base "$1" "$b" "$t" "$2" none 2>/dev/null)"; echo "$w"
  case "$w" in red*) red_confirm "$w" "$1" "$b" "$t" "$2" none 2>/dev/null ;; esac
)
shrepo() {  # shrepo <name> <suite as the change has it>: f.sh says 1 on the base and 2 with the change
  local d="$TMP/$1"; git init -q "$d"; mkdir -p "$d/tests" "$d/.ticket-to-pr"; cp "$ROOT/.ticket-to-pr/test-cmd" "$d/.ticket-to-pr/"
  echo 'f() { echo 1; }' > "$d/f.sh"; git -C "$d" add -A; git -C "$d" commit -qm base
  echo 'f() { echo 2; }' > "$d/f.sh"; printf '%s\n' "$2" > "$d/tests/f.sh"; echo "$d"
}
SUITE='. ./f.sh; n=0; check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; n=1; fi; }'
nomatch="no named test fails on the base and passes with the change"
rc="$TMP/rc"; d="$(shrepo rc-fix "$SUITE
check 'f says two' \"\$(f)\" 2; check 'always so' 1 1; exit \$n")"
check "red_confirm: a shell regression is proven" "$(confirm "$d" "$rc-fix")" "$(printf 'red\nred')"
check "  by the test that changed, not by the one that always passed" "$(cat "$rc-fix/red-proof")" "f says two"
check "  the PR names it and the commit" "$(. "$ROOT/local/lib/prbody.sh"; red_proof_text "$rc-fix" red abc1234)" " \` f says two \` fails without the change and passes with it (commit abc1234)."
check "  no checkout is left" "$(find "$rc-fix" -maxdepth 1 \( -name redbase -o -name redhead \))" ""
d="$(shrepo rc-both "$SUITE
check 'always so' 1 1; exit \$n")"
check "red_confirm: a suite that passes on both is green, and not run again" "$(confirm "$d" "$rc-both"; [ ! -e "$rc-both/redhead.log" ] || echo again)" green
d="$(shrepo rc-other "$SUITE
check 'broken anyway' 1 2; check 'always so' 1 1; exit \$n")"
check "red_confirm: a failure the change does not mend is no proof" "$(confirm "$d" "$rc-other")" "$(printf 'red\nunknown (%s)' "$nomatch")"
d="$(shrepo rc-crash "$SUITE
[ \"\$(f)\" = 2 ] || { echo 'not ok 1'; nosuchcommand; exit 1; }; echo 'ok   it ran'")"
check "red_confirm: a printed marker and a crash are no proof" "$(confirm "$d" "$rc-crash")" "$(printf 'red\nunknown (%s)' "$nomatch")"
d="$(shrepo rc-twice "$SUITE
check same \"\$(f)\" 2; check same 1 1; exit \$n")"
check "red_confirm: a name used twice proves nothing" "$(confirm "$d" "$rc-twice")" "$(printf 'red\nunknown (%s)' "$nomatch")"
d="$(shrepo rc-exit "$SUITE
check 'f says two' \"\$(f)\" 2; exit 3")"
check "red_confirm: printed lines need the exit status to agree" "$(confirm "$d" "$rc-exit")" "$(printf 'red\nunknown (the changed tests'"'"' command fails with the change)')"
d="$(shrepo rc-syntax 'if then')"
check "a suite that cannot be parsed is no red at all" "$(confirm "$d" "$rc-syntax")" "unknown (no test failed: a build or environment error)"
d="$(shrepo rc-cmd "$SUITE
check 'broken anyway' 1 2; exit \$n")"; echo "sh -c 'echo ok   broken anyway'" > "$d/.ticket-to-pr/test-cmd"
check "red_confirm: the base's test-cmd runs, never the change's" "$(confirm "$d" "$rc-cmd" | tail -1)" "unknown ($nomatch)"
check "red_judge: jest's FAIL line for a file that could not run is no failed test" "$(judge 'FAIL web/x.test.js\n  Test suite failed to run\n')" "unknown (no test failed: a build or environment error)"
check "red_judge: go's FAIL line for a package that did not build is none either" "$(judge 'FAIL\tex.com/m [build failed]\n')" "unknown (no test failed: a build or environment error)"
check "red_verdict: an unproven red blocks a bug" "$(RED_ON_BASE=block; red_verdict "unknown ($nomatch)" bug)" block

# --- redcases.py: what each runner's own report says ---------------------------------------------
cases() {  # cases <word> <groups> <base status> <change status>: on $TMP/cs/{b,h}* as the test wrote them
  python3 "$RED_CASES" "$1" "$2" "$TMP/cs/b" "$3" "$TMP/cs/h" "$4" | paste -sd'|' -; rm -rf "$TMP/cs"; mkdir -p "$TMP/cs"
}
mkdir -p "$TMP/cs"
gocase() { printf '{"Action":"%s","Package":"m","Test":"%s"}\n' "$@"; }
gocase fail TestA fail TestA/x pass TestB > "$TMP/cs/b.log"; gocase pass TestA pass TestA/x pass TestB > "$TMP/cs/h.log"
check "redcases: Go, the subtest that changed" "$(cases red go 1 0)" "proven|m TestA/x"
gocase fail TestA > "$TMP/cs/b.log"; gocase skip TestA > "$TMP/cs/h.log"
check "redcases: a test skipped with the change is no pass" "$(cases red go 1 0)" "not proven|$nomatch"
gocase fail TestA > "$TMP/cs/b.log"; gocase pass TestA > "$TMP/cs/h.log"
check "redcases: a run that timed out is no proof" "$(cases red go 124 0)" "not proven|the changed tests ran out of time"
: > "$TMP/cs/b.log"; gocase pass TestNew > "$TMP/cs/h.log"
check "redcases: a new API: a test that passes with the change" "$(cases 'red (new API)' go 1 0)" "proven|m TestNew"
: > "$TMP/cs/b.log"; gocase fail TestNew > "$TMP/cs/h.log"
check "redcases: a new API whose test fails with the change is not" "$(cases 'red (new API)' go 1 1)" "not proven|no named test passes with the change"
printf '<testsuite><testcase classname="t" name="a"><failure/></testcase><testcase classname="t" name="b"><error/></testcase></testsuite>' > "$TMP/cs/b-junit.xml"
printf '<testsuite><testcase classname="t" name="a"/><testcase classname="t" name="b"/></testsuite>' > "$TMP/cs/h-junit.xml"
check "redcases: pytest, a failure and not an error; a coverage limit's status does not matter" "$(cases red py 1 1)" "proven|t::a"
printf '<!DOCTYPE x [<!ENTITY a "b">]><testsuite><testcase name="a"><failure/></testcase></testsuite>' > "$TMP/cs/b-junit.xml"; cp "$TMP/cs/b-junit.xml" "$TMP/cs/h-junit.xml"
check "redcases: a report with entities is not read" "$(cases red py 1 0)" "not proven|the test runner does not name its tests, so none could be matched"
jscase() { printf '{"testResults":[{"name":"/work/a.test.js","assertionResults":[{"fullName":"g adds","status":"%s"}]}]}' "$1"; }
jscase failed > "$TMP/cs/b-js-1.json"; jscase passed > "$TMP/cs/h-js-1.json"
check "redcases: jest's and vitest's JSON" "$(cases red js 1 0)" "proven|a.test.js g adds"
printf '✖ b.test.js (3ms)\n▶ g\n  ✖ adds (1.2ms)\n✖ g (2ms)\nℹ fail 1\n\n✖ failing tests:\n\n✖ adds (1.2ms)\n' > "$TMP/cs/b.log"
printf '✔ b.test.js (3ms)\n▶ g\n  ✔ adds (0.2ms)\n✔ g (1ms)\n' > "$TMP/cs/h.log"
check "redcases: node:test's own report, by the titles above; a file is no test" "$(cases red js 1 0)" "proven|g > adds"
printf '# Subtest: g\n    # Subtest: adds\n    not ok 1 - adds\nnot ok 1 - g\nok 2 - s # SKIP\n' > "$TMP/cs/b.log"
printf '# Subtest: g\n    # Subtest: adds\n    ok 1 - adds\nok 1 - g\nok 2 - s\n' > "$TMP/cs/h.log"
check "redcases: TAP, nested, a skip on the base is no failure" "$(cases red js 1 0)" "proven|g > adds"
printf '::tp-red:: group go\nnot ok 1 - x\n::tp-red:: group js\nok 1 - x\n' > "$TMP/cs/b.log"; printf 'ok 1 - x\n' > "$TMP/cs/h.log"
check "redcases: a group is read from its own part of the log" "$(cases red js 1 0)" "not proven|$nomatch"
printf 'Tests:       1 failed, 1 total\n' > "$TMP/cs/b.log"; printf 'Tests:       1 passed, 1 total\n' > "$TMP/cs/h.log"
check "redcases: a runner that names no test" "$(cases red js 1 0)" "not proven|the test runner does not name its tests, so none could be matched"
printf 'FAIL a\033[31m\342\200\256b\n' > "$TMP/cs/b.log"; printf 'ok   a\342\200\256b\n' > "$TMP/cs/h.log"
check "redcases: a name comes out without control characters" "$(cases red custom 1 0)" "proven|a b"
rep() { mkdir -p "$TMP/rep"; jq -n --arg t "$1" '{scripts: {test: $t}}' > "$TMP/rep/package.json"; RED_REPORT="${2:-1}" js_report "$TMP/rep" .; }
check "js_report: each runner's flag, on the script's last command only" "$(rep 'mocha'; rep 'xo && ava'; rep 'jest && eslint .'; rep 'node --test')" " --reporter tap --tap"
has   "js_report: jest by its path" "$(rep 'node_modules/.bin/jest --ci')" ' --json --outputFile="$TP_RED_DIR/js-'
has   "js_report: vitest keeps its own output too" "$(rep 'vitest run')" ' --reporter=default --reporter=json --outputFile.json="$TP_RED_DIR/js-'
check "js_report: nothing outside red on base" "$(rep mocha 0)" ""

# --- live: red on base in the box (ops/scripts/redcases.sh plus assertion and new-API cases) ----
if [ "${1:-}" = --live ]; then
  export TP_HOME="$TMP/tp-home"; mkdir -p "$TP_HOME"
  BOX_CACHE=tp-gates-test; ensure_cache "$BOX_CACHE" >/dev/null 2>&1 || fail "live: docker volume"
  # live <name> <net> <want> <setup function>: the base commit, then the change, then red_on_base.
  live() {
    local w="$TMP/live-$4-$2/work" run="$TMP/live-$4-$2/run" b t r
    mkdir -p "$w" "$run"; git init -q "$w"
    (cd "$w" && "$4" base) && git -C "$w" add -A && git -C "$w" commit -qm base; b="$(git -C "$w" rev-parse HEAD)"
    (cd "$w" && "$4" change) && git -C "$w" add -A; t="$(git -C "$w" write-tree)"; git -C "$w" reset -q
    r="$(red_on_base "$w" "$b" "$t" "$run" "$2" 2>/dev/null)"
    case "$r" in red*) r="$(red_confirm "$r" "$w" "$b" "$t" "$run" "$2" 2>/dev/null)" ;; esac
    check "live red_on_base: $1" "$r" "$3"
    [ "$r" = "$3" ] || tail -5 "$run/redbase.log" | sed 's/^/    /'
  }
  gomod() { printf 'module ex.com/%s\n\ngo 1.22\n' "$1" > "$2"; }
  go_newapi() { if [ "$1" = base ]; then gomod m go.mod; printf 'package m\nfunc Old() int { return 1 }\n' > m.go
    else printf 'package m\nfunc Old() int { return 1 }\nfunc New() int { return 42 }\n' > m.go
         printf 'package m\nimport "testing"\nfunc TestNew(t *testing.T){ _ = New }\n' > new_test.go; fi; }
  go_nested() { if [ "$1" = base ]; then gomod root go.mod; mkdir -p sub/pkg; gomod sub sub/go.mod
         printf 'package pkg\nfunc F() int { return 1 }\n' > sub/pkg/f.go; printf 'package root\n' > r.go
    else printf '// tweak\n' >> sub/pkg/f.go
         printf 'package pkg\nimport "testing"\nfunc TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\n' > sub/pkg/f_test.go; fi; }
  go_plain() { if [ "$1" = base ]; then gomod m go.mod; printf 'package m\nfunc F() int { return 1 }\n' > m.go
    else printf '// tweak\n' >> m.go; printf 'package m\nimport "testing"\nfunc TestF(t *testing.T){ if F()!=1 { t.Fatal() } }\n' > m_test.go; fi; }
  go_assert() { if [ "$1" = base ]; then gomod m go.mod; printf 'package m\nfunc F() int { return 1 }\n' > m.go
    else printf 'package m\nfunc F() int { return 2 }\n' > m.go
         printf 'package m\nimport "testing"\nfunc TestF(t *testing.T){ if F()!=2 { t.Fatal() } }\n' > m_test.go; fi; }
  go_unrelated() { if [ "$1" = base ]; then go_plain base
         printf 'package m\nimport "testing"\nfunc TestOld(t *testing.T){ t.Fatal("broken on base, not the change") }\n' > old_test.go
    else go_plain change; fi; }
  go_broken() { if [ "$1" = base ]; then gomod m go.mod; printf 'package m\nfunc F() int { return 1 }\n' > m.go
    else printf 'package m\nimport "testing"\nfunc TestF(t *testing.T){ if Missing()!=1 { t.Fatal() } }\n' > m_test.go; fi; }
  py_base() { printf '[project]\nname="p"\nversion="0"\n' > pyproject.toml; mkdir -p p tests; printf 'def f(): return 1\n' > p/__init__.py; }
  py_trivial() { if [ "$1" = base ]; then py_base; else printf '# tweak\n' >> p/__init__.py; printf 'def test_f():\n    assert True\n' > tests/test_f.py; fi; }
  py_assert() { if [ "$1" = base ]; then py_base; else printf 'def f(): return 2\n' > p/__init__.py
         printf 'import p\ndef test_f():\n    assert p.f() == 2\n' > tests/test_f.py; fi; }
  py_newapi() { if [ "$1" = base ]; then py_base; else printf 'def f(): return 1\ndef g(): return 3\n' > p/__init__.py
         printf 'import p\ndef test_g():\n    assert p.g() == 3\n' > tests/test_g.py; fi; }
  live "Go test of a new function that asserts nothing" bridge "red (new API)" go_newapi
  live "Go nested module, passes on base"   bridge green go_nested
  live "Go plain module, passes on base"    bridge green go_plain
  live "Go assertion fails on base"         bridge red go_assert
  live "Go: a test broken on base that the change does not touch is not run" bridge green go_unrelated
  live "Go test of a name nobody defines"   bridge "unknown (no test failed: a build or environment error)" go_broken
  live "Python with no network: no pytest"  none   "unknown (no test failed: a build or environment error)" py_trivial
  live "Python passes on base"              bridge green py_trivial
  live "Python assertion fails on base"     bridge red py_assert
  live "Python lacks the new function"      bridge "red (new API)" py_newapi
  py_datafile() { if [ "$1" = base ]; then py_base; else mkdir -p tests/data; printf 'a and b' > tests/data/pair.txt
         printf 'import pathlib\ndef test_pair():\n    assert (pathlib.Path(__file__).parent / "data" / "pair.txt").read_text() == "a and b"\n' > tests/test_pair.py; fi; }
  live "Python test of its own new fixture passes on base" bridge green py_datafile
  py_conftest() { if [ "$1" = base ]; then py_base; else printf 'def f(): return 2\n' > p/__init__.py
         printf 'import pytest\n@pytest.fixture\ndef want():\n    return 2\n' > tests/conftest.py
         printf 'import p\ndef test_f(want):\n    assert p.f() == want\n' > tests/test_f.py; fi; }
  live "Python test of a new conftest fixture fails on base (eval3 fp-conftest)" bridge red py_conftest
  mixed() { if [ "$1" = base ]; then gomod m go.mod; printf 'package m\nfunc F() int { return 1 }\n' > m.go; py_base
    else printf 'package m\nimport "testing"\nfunc TestF(t *testing.T){ if F()!=%s { t.Fatal() } }\n' "$2" > m_test.go
         printf 'package m\nfunc F() int { return %s }\n' "$2" > m.go; printf 'def f(): return %s\n' "$3" > p/__init__.py
         printf 'import p\ndef test_f():\n    assert p.f() == %s\n' "$3" > tests/test_f.py; fi; }
  mixed_go() { mixed "$1" 2 1; }; mixed_py() { mixed "$1" 1 2; }; mixed_none() { mixed "$1" 1 1; }
  live "Go and Python tests, the Go one fails on base"     bridge red mixed_go
  live "Go and Python tests, the Python one fails on base" bridge red mixed_py
  live "Go and Python tests, both pass on base"            bridge green mixed_none
  node_base() { printf '{"name":"n","version":"0.0.0","scripts":{"test":"node --test"}}\n' > package.json; printf 'exports.f = () => 1\n' > m.js; }
  node_assert() { if [ "$1" = base ]; then node_base; else printf 'exports.f = () => 2\n' > m.js
         printf 'const t = require("node:test"), a = require("node:assert")\nt.test("f", () => a.strictEqual(require("./m").f(), 2))\n' > m.test.js; fi; }
  node_plain() { if [ "$1" = base ]; then node_base; else printf '// tweak\n' >> m.js
         printf 'const t = require("node:test"), a = require("node:assert")\nt.test("f", () => a.strictEqual(require("./m").f(), 1))\n' > m.test.js; fi; }
  live "Node with no lockfile: node:test fails on base" bridge red node_assert
  live "Node with no lockfile: passes on base"          bridge green node_plain
  # Python and a frontend in web/ together: each runs its own command.
  web_base() { py_base; mkdir -p web; printf '{"name":"w","version":"0.0.0","scripts":{"test":"node --test"}}\n' > web/package.json; printf 'exports.f = () => 1\n' > web/m.js; }
  webpy() { if [ "$1" = base ]; then web_base; else printf 'def f(): return %s\n' "$3" > p/__init__.py
         printf 'import p\ndef test_f():\n    assert p.f() == %s\n' "$3" > tests/test_f.py
         printf 'exports.f = () => %s\n' "$2" > web/m.js
         printf 'const t = require("node:test"), a = require("node:assert")\nt.test("f", () => a.strictEqual(require("./m").f(), %s))\n' "$2" > web/m.test.js; fi; }
  webpy_js() { webpy "$1" 2 1; }; webpy_py() { webpy "$1" 1 2; }; webpy_both() { webpy "$1" 2 2; }; webpy_none() { webpy "$1" 1 1; }
  live "Python and a frontend in web/: only the JS one fails on base"     bridge red webpy_js
  live "Python and a frontend in web/: only the Python one fails on base" bridge red webpy_py
  live "Python and a frontend in web/: both fail on base"                 bridge red webpy_both
  live "Python and a frontend in web/: both pass on base"                 bridge green webpy_none
  docker volume rm -f "$BOX_CACHE" >/dev/null 2>&1 || true
else
  echo "(live red-on-base cases skipped: bash tests/gates.sh --live)"
fi

TP_END=1
echo
tests_end
