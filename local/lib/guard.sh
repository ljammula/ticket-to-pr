#!/usr/bin/env bash
# What a change may not do, checked after the agent and before the gate. Sourced, never run: by
# local/run.sh, and by the gate job of .github/workflows/ticket.yml (fetched at kit-ref), which
# defines say like box.sh. guard: 1 = refused, the reason said. guard_warnings: lines for the PR.

# Paths the agent may not change: the kit's, the runner's config, the lint and type settings.
PROTECTED='^(\.github/|\.claude/|\.ticket-to-pr/|scripts/|backlog/|AGENTS\.md$|CLAUDE\.md$|(GNU)?[Mm]akefile$)|(^|/)(engineering-standards\.md|design-guide/.*|\.golangci\.yml|\.?ruff\.toml|mypy\.ini|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'
# Git's own settings, refused: an attribute can hide a file's diff or mark it generated,
# a submodule can swap in other code.
GIT_META='(^|/)\.gitattributes$|^\.gitmodules$'
TEST_FILE='(_test\.go|(^|/)test_[^/]*\.py|_test\.py|\.(test|spec)\.[cm]?[jt]sx?|(^|(^|/)(tests?|__tests__)/(.*/)?)test(-[^/]*)?\.[cm]?[jt]sx?|\.test-d\.[cm]?tsx?|(^|/)__tests__/[^/]*\.[cm]?[jt]sx?|(Test|Tests|IT|TestCase)\.(java|kt)|(^|/)src/test/.*\.(java|kt|scala|groovy))$'
# A bare test.js or test-*.js is a test at the top or in a test folder (node --test, mocha), not as
# a source file (src/commands/test.js), unless the repo runs ava (TP_AVA, ava_repo), which runs its
# test.js, src/test.js and any test-*.js.
AVA_TEST_FILE='^((src|source)/)?test\.[cm]?[jt]sx?$|(^|/)test-[^/]*\.[cm]?[jt]sx?$'
# A JS helper named like ava's test-*.js (test-utils.js) is no test (is_test_file): test_kind calls
# it a helper in a test folder, else nothing. Not a *.test.* or *.spec.* name, nor where ava runs it
# (outside its helper and fixture folders).
AVA_HELPER_DIR='(^|/)(_[^/]*|helpers?|__helpers?__|fixtures?|__fixtures?__)/'
TEST_HELPER_NAME='(^|/)test-(utils?|helpers?|setup|support|fixtures?|common|shared|lib|env|data|server|harness|config|mocks?|stubs?|globals?|types?)([-.][^/]*)?\.[cm]?[jt]sx?$'
# C1 controls (U+0080-U+009F), bidi marks and controls (U+200E-U+200F, U+061C, U+202A-U+202E,
# U+2066-U+2069) and line and paragraph separators (U+2028-U+2029), as UTF-8 bytes.
UNI_CTRL=$'\xc2[\x80-\x9f]|\xd8\x9c|\xe2\x80[\x8e\x8f\xa8-\xae]|\xe2\x81[\xa6-\xa9]'
DOC_FILES=(':!*.md' ':!*.mdx' ':!*.txt' ':!*.rst')   # not checked for skip markers
# Skipped, focused, expected-to-fail or pending tests in Go (t.Skip, b.Skip, suite.T().Skip), Python,
# JS (.skip.each and .only.each too) and JUnit. Jasmine's
# fit/xit need a quoted name next, so model.fit( and def fit( are not tests. Python's skips by an
# imported name too (from unittest import skip; from pytest import mark) or a module alias
# (import unittest as ut; @ut.skip): the gate's rerun on the base is the real check, this tells the
# agent early.
SKIP_ADDED='\b[tb]\.Skip|\bT\(\)\.Skip|pytest\.(mark\.(skip|xfail)|skip\(|xfail\(|(skip|xfail)\.Exception)|unittest\.(skip|expectedFailure)|@expectedFailure|\bskipTest\(|^[[:space:]]*from[[:space:]]+(unittest|pytest)[.[:alnum:]_]*[[:space:]]+import[[:space:]].*\b(skip|xfail|expectedFailure)\b|(^|[^.[:alnum:]_])mark\.(skip|xfail)|^[[:space:]]*@(skip(If|Unless)?|xfail)\b|^[[:space:]]*@[A-Za-z_][A-Za-z0-9_.]*\.(skip(If|Unless)?|expectedFailure)\b|\bSkipTest\b|\b(Skipped|XFailed)\(|\b(it|test|describe|context|suite)(\.(concurrent|serial|sequential))?\.(skip|only|todo|fails|failing|skipIf|runIf)\b|@(Disabled[A-Za-z]*|Ignore)\b|(^|[^.[:alnum:]_])[xf](it|test|describe|context)\([[:space:]]*'"['\"\`]"
# JS test options that skip, focus or expect a failure (test("t", { skip: !process.env.FULL }, fn),
# vitest's and node:test's): js_skip_opts finds them in JS test files, over lines too.
JS_SKIP_OPT='(skip|only|todo|fails)'
# pytest.importorskip: fine in a new test file (an optional dependency), refused anywhere else,
# where it can skip tests that ran before (a conftest's skips its whole folder).
IMPORTORSKIP='\bimportorskip\b'
# pytest hooks that can change a test's outcome or which tests run (by def, by assignment or by
# hookimpl specname), plugins loaded by name, and pytest11 entry points: refused in any added line
# of Python code or Python packaging, since a plugin need not sit next to the tests.
PYTEST_HOOK='^(def[[:space:]]+)?pytest_(runtest_[a-z_]*|collect[a-z_]*|pycollect_[a-z_]*|ignore_collect|report_(teststatus|to_serializable|from_serializable)|make_[a-z_]*|pyfunc_call|terminal_summary|sessionfinish|cmdline_[a-z_]*|load_initial_conftests)\b|specname[[:space:]]*=[[:space:]]*.pytest_|^pytest_plugins[[:space:]]*\+?=|PYTEST_PLUGINS|\bpytest11\b'
PYTEST_HOOK_FILES=('*.py' '*.toml' '*.cfg' '*.ini')
# Test-runner settings that drop tests from the run, in the files that hold them.
TEST_SELECT='collect_ignore|pytest_ignore_collect|addopts|norecursedirs|testpaths|python_(files|classes|functions)|--deselect|--ignore(-glob)?[= ]|test(PathIgnorePatterns|Match|Regex)'
TEST_SELECT_FILES=('*conftest.py' '*pyproject.toml' '*setup.cfg' '*pytest.ini' '*tox.ini' '*jest.config.*' '*vitest.config.*' '*package.json')
# Vitest's and Jest's settings that choose the test files (eval7: an exclude added to vite.config.js),
# where they live: vite or vitest config (its test block), jest config (all of it), package.json (its
# jest or vitest block), vitest workspace or projects files (all of them, every line). Changed: refused.
JS_SELECT_FILES='(^|/)((vite|vitest|jest)\.config\.[^/]*|vitest\.(workspace|projects)\.[^/]*|package\.json)$'
JS_SELECT_KEYS='include|exclude|dir|roots?|projects|workspace|testMatch|testRegex|testPathIgnorePatterns|testPathPattern|testNamePattern|modulePathIgnorePatterns|includeSource|passWithNoTests'
# Test-runner config: edits are often fine (a fixture), so they are named on the PR, not refused.
TEST_CONFIG='(^|/)(conftest\.py|pytest\.ini|tox\.ini|\.coveragerc|noxfile\.py|(jest|vitest|karma|playwright)\.conf(ig)?\.[^/]*|vitest\.(workspace|projects)\.[^/]*|\.mocharc[^/]*|phpunit\.xml(\.dist)?)$'
# Dev-tool files that run commands on whoever opens or checks out the branch (editor tasks and
# settings, direnv, git hook managers, tool-version managers, package-manager and build-wrapper
# settings, cloud dev environments), and coding agents' settings and instructions (MCP servers,
# hooks, rules, AGENTS.md below the top): named on the PR with their diff.
DEV_TOOLS='(^|/)(\.vscode|\.idea|\.devcontainer|\.husky|\.mvn|\.claude|\.cursor|\.opencode|\.gemini|\.codex|\.zed)/|(^|/)(\.envrc|\.pre-commit-config\.yaml|\.?mise\.toml|\.tool-versions|\.npmrc|\.yarnrc[^/]*|\.gitpod\.ya?ml|\.mcp\.json|CLAUDE(\.local)?\.md|AGENTS\.md|GEMINI\.md|[^/]*\.override\.md|\.cursorrules|opencode\.jsonc?)$|(^|/)\.cargo/config[^/]*$'
# Where tests live, in any language: a code file there that the patterns above miss (mocha's
# test/a.js, tests/helpers.py) is a test or a helper the tests run; anything else there is data.
TEST_DIR='(^|/)(tests?|specs?|__tests__|testdata|testutils?|testhelpers?)/'
TEST_SPEC='(_spec|\.spec|\.test)\.[^/.]+$'
# Expected output a test compares against, wherever it sits (Go's testdata, Jest's snapshots).
TEST_DATA='(^|/)(testdata|__snapshots__|fixtures?|golden)/|\.(golden|snap)$'
CODE_EXT='\.(go|py|pyi|[cm]?[jt]sx?|java|kt|kts|scala|groovy|rs|rb|php|c|h|cc|cpp|hpp|cs|swift|vue|svelte|sh|exs?)$'
ASSERTION='\bassert|\bexpect\(|\bt\.(Error|Errorf|Fatal|Fatalf|Fail|FailNow)\b|\brequire\.|\.(toBe|toEqual|should)\b|\bverify\('
JS_RUNNER='"test(:[^"]*)?"[[:space:]]*:|\b(setupFiles(AfterEnv)?|reporters?|testRunner|globalSetup|globalTeardown|testResultsProcessor|snapshotResolver|testEnvironment)\b'
GO_BUILD_TAG='^\+[[:space:]]*//[[:space:]]*(go:build|\+build)'
# Formatter and linter settings (ops4: paths added to .prettierignore to pass a format check): a
# change to them is named on the PR with its diff; an ignore added for a file the change edits is
# refused. Whole files; INI or TOML sections of shared files; package.json keys. (ruff.toml,
# mypy.ini, .golangci.yml and eslint's configs are PROTECTED.)
LINT_FILES='(^|/)(\.prettierignore|\.prettierrc[^/]*|prettier\.config\.[^/]*|\.eslintignore|\.markdownlint(ignore|rc|(-cli2)?\.[^/]*)|\.codespellrc|\.flake8|\.?pylintrc|\.golangci\.(yaml|toml|json)|\.editorconfig|\.stylelint(ignore|rc[^/]*)|biome\.jsonc?|\.yamllint(\.ya?ml)?|\.rubocop\.yml|\.shellcheckrc)$'
LINT_SECTIONS='^\[(tool\.(ruff|mypy|black|isort|codespell|pylint|flake8|pyright|pydocstyle|pycodestyle)([].]|$)|(flake8|mypy|isort|codespell|pycodestyle|pydocstyle|pylint)([]:.-]|$))'
LINT_SECTION_FILES='(^|/)(pyproject\.toml|setup\.cfg|tox\.ini)$'
LINT_JSON_KEYS='prettier|eslintConfig|eslintIgnore|stylelint|markdownlint'

# guard <work> <base> [plan dir]: stage the change and refuse protected paths, tests deleted or
# taken out of a kept file (a move to another test file, or a rename, is fine), skipped tests (also
# by importorskip, a JS test option (test("t", { skip: x }, fn)), a return or goto added to a test
# the base had, moved or renamed or not, a JS test the base had put under more conditions (if, while,
# skipIf, a skip option, an alias) or given a ctx.skip(), a JS test function rebound (const it = c ?
# global.it : noop, global.it = ...), or a TestMain that runs none or drops its result), runner
# settings (vitest's and jest's too), pytest hooks and plugins that drop or relabel tests, formatter
# or linter ignores for files the change edits, control characters (C0, C1, bidi marks, line
# separators), quotes and backslashes in names, symlinks, gitlinks, a dropped executable bit
# (100755 to 100644) and folders git takes for a repository. A conditional skip in a new test or block (skipif, test.skipIf(cond), { skip: cond })
# around new tests only is a warning. The plan dir is staged even where gitignored, and is checked like the rest, but a change
# to it alone is not a change: the build must change code.
guard() {
  local work="$1" base="$2" pdir="${3:-}" changed bad TP_AVA ns gone moves
  # Before git reads a file of the change: an attribute could run a filter from your git config.
  bad="$(attrs_changed "$work" "$base" "$pdir")"
  [ -z "$bad" ] || { say "the agent added, changed or removed a .gitattributes, which can make git run a program when it reads the change: $(printf '%s\n' "$bad" | head -3 | paste -sd, -)"; return 1; }
  TP_AVA="$(ava_repo "$work" "$base")"
  git -C "$work" add -A
  [ -z "$pdir" ] || [ ! -d "$work/$pdir" ] || git -C "$work" add -f -- "$pdir"
  # --no-renames throughout: a test renamed out of the runner's sight (x_test.go.bak) is deleted.
  changed="$(gitn -C "$work" diff --cached --no-renames --name-only "$base")"
  [ -n "$(printf '%s\n' "$changed" | grep -v -e '^$' ${pdir:+-e "^$pdir/"} || true)" ] \
    || { say "the agent made no change${pdir:+ outside the plan}"; return 1; }
  guard_paths || return 1
  guard_tests
}


# guard_paths: guard's refusals by path and file mode (guard's locals).
guard_paths() {
  # A control character (a newline, an escape) in a path: every list of names here, and the host's
  # checks after it (repo_shaped, git_home), would read it as other paths. A C1 control or a bidi
  # override (sec12) shows a terminal or the PR other text than the name. git quotes such a path,
  # and one with a " or a backslash even under gitn, so no pattern would match it: refused too.
  if [ "$(git -C "$work" diff --cached --no-renames --name-only -z "$base" | LC_ALL=C tr -dc '\001-\037\177"\134' | wc -c | tr -d ' ')" != 0 ] \
     || git -C "$work" diff --cached --no-renames --name-only -z "$base" | tr '\0' '\n' | LC_ALL=C has_line "$UNI_CTRL"; then
    say "the agent added paths with a control character (a newline, an escape) in the name, or a bidi mark, a quote or a backslash: $(git -C "$work" -c core.quotePath=true diff --cached --no-renames --name-only "$base" | grep '^"' | head -3 | paste -sd, -)"; return 1
  fi
  bad="$(printf '%s\n' "$changed" | fold_match "$PROTECTED|$GIT_META")" || { say "the runner could not compare the changed names with the protected ones"; return 1; }
  [ -z "$bad" ] || { say "the agent changed protected paths: $bad"; return 1; }
  # A test file, or code in a test folder, deleted: refused unless every test it held was added to
  # another changed test file (a move, named on the PR) or renamed there (test_gone).
  ns="$(gitn -C "$work" diff --cached --no-renames --name-status "$base")"
  gone="$(test_gone "$work" "$base" "" "$ns")"; moves="$(test_moves "$work" "$base" "" "$ns")"
  bad="$( { printf '%s\n' "$moves" | awk -F'\t' '$1 == "D" && $3 == "" { print $2 }'
            printf '%s\n' "$gone" | awk -F'\t' '$1 == "D" && $4 == "gone" { print $2 " (" $3 ")" }'; } | sort -u | paste -sd, -)"
  [ -z "$bad" ] || { say "the agent deleted or renamed tests: $bad"; return 1; }
  # A test taken out of a file the change keeps (eval4 deltestfn), unless moved or renamed.
  bad="$(printf '%s\n' "$gone" | awk -F'\t' '$1 == "M" && $4 == "gone" { print $2 " (" $3 ")" }' | sort -u | paste -sd, -)"
  [ -z "$bad" ] || { say "the agent removed tests (not moved or renamed into a changed test file): $bad"; return 1; }
  bad="$(gitn -C "$work" diff --cached --no-renames --raw "$base" | awk '$2 == "120000" { sub(/^[^\t]*\t/, ""); print }')"
  [ -z "$bad" ] || { say "the agent added symlinks: $bad"; return 1; }
  # A file that was executable in the base and is not now (an editor that rewrites through a temp
  # file drops it; run.sh restores it first, keep_exec): a script the gate or a hook runs would break.
  bad="$(gitn -C "$work" diff --cached --no-renames --raw "$base" | awk '$1 == ":100755" && $2 == "100644" { sub(/^[^\t]*\t/, ""); print }' | paste -sd' ' -)"
  [ -z "$bad" ] || { say "the agent dropped the executable bit: $bad"; return 1; }
  # A gitlink (a nested repo's commit) is code the diff does not show.
  bad="$(gitn -C "$work" diff --cached --no-renames --raw "$base" | awk '$2 == "160000" { sub(/^[^\t]*\t/, ""); print }')"
  [ -z "$bad" ] || { say "the agent added or changed a submodule (gitlink): $bad"; return 1; }
  # A folder git takes for a bare repository (repo_shaped) runs its config for whoever runs git in
  # it: refused where the change touches anything in one. So is a .git below the top (a gitfile
  # can aim git at such a folder) that is not a submodule's.
  bad="$(awk 'FILENAME == ARGV[1] { r[$0] = 1; next } { for (d in r) if (index($0, d "/") == 1) { print d; delete r[d] } }' \
    <(git -C "$work" ls-files -z | tr '\0' '\n' | repo_shaped) <(printf '%s\n' "$changed") | paste -sd, -)"
  [ -z "$bad" ] || { say "the agent added or changed a folder git takes for a repository (HEAD with refs, objects or commondir): $bad"; return 1; }
  bad="$( (cd "$work" && find . -mindepth 2 -iname .git -print) | cut -c3- \
    | awk 'FILENAME == ARGV[1] { s[$0] = 1; next } { p = $0; while (sub(/\/[^\/]*$/, "", p)) if (p in s) next; print }' \
      <(gitn -C "$work" ls-files -s | awk '$1 == "160000" { sub(/^[^\t]*\t/, ""); print }') - | awk 'NR <= 3' | paste -sd, -)"
  [ -z "$bad" ] || { say "the work tree holds a nested .git, which can aim git at a config of its own: $bad"; return 1; }
}

# guard_tests: guard's refusals of tests skipped, taken out of the run or weakened (guard's locals).
guard_tests() {
  # A build constraint added to an existing Go test file takes it out of the gate's run.
  if git -C "$work" diff --cached --no-ext-diff --no-textconv --no-color --no-renames -U0 --diff-filter=M "$base" -- '*_test.go' | has_line "$GO_BUILD_TAG"; then
    say "the agent added a build constraint to a test file"; return 1
  fi
  if git -C "$work" diff --cached --no-ext-diff --no-textconv --no-color --no-renames -U0 "$base" -- "${TEST_SELECT_FILES[@]}" | grep -E '^\+' | has_line "$TEST_SELECT"; then
    say "the agent changed which tests the runner collects (addopts, collect_ignore, testpaths...)"; return 1
  fi
  while IFS= read -r f; do
    [ "$(git -C "$work" show "$base:$f" 2>/dev/null | js_select "$f")" = "$(blob "$work" "" "$f" | js_select "$f")" ] \
      || { say "the agent changed which test files vitest or jest runs (include, exclude, roots, testMatch...): $f"; return 1; }
  done < <(printf '%s\n' "$changed" | grep -E "$JS_SELECT_FILES")
  bad="$(lint_changes "$work" "$base" "" "$ns" | awk -F'\t' '$1 == "ignore" && n++ < 3 { print $2 ": " $3 " ignores " $4 }' | paste -sd';' -)"
  [ -z "$bad" ] || { say "the agent added a formatter or linter ignore for a file it changes (fix the file instead): $bad"; return 1; }
  # Code only: a plan or a doc may quote the rule ("no t.Skip") without skipping anything.
  # A skip that holds whatever the run is refused; a conditional one in a new test (skipif,
  # testing.Short()) is named on the PR (guard_warnings).
  bad="$(skip_hits "$work" "$base" "" "$ns" | awk -F'\t' '$1 == "uncond" { print $2 }')"
  [ -z "$bad" ] || { say "the agent added a skipped or focused test: $(head -1 <<<"$bad")"; return 1; }
  # An existing JS test put under more conditions (eval14 wrap): the gate's run may not meet them, and
  # node:test or mocha repos do not compare tests with the base. So is a ctx.skip() or this.skip() added to one.
  bad="$(js_wraps "$work" "$base" "" "$ns" | awk 'n++ < 3' | paste -sd';' -)"
  [ -z "$bad" ] || { say "the agent put an existing test under more conditions than it had (if, else, switch, while, for, do, skipIf, runIf, a skip option, && or ?, or a call through another name than it, test or describe), where the gate may not run it (leave it as it was; add a new test instead): $bad"; return 1; }
  # A test function pointed elsewhere (const it = c ? global.it : () => {}, global.it = ...): the
  # tests above read as tests and may not run.
  bad="$(js_rebinds "$work" "$base" "" "$ns" | awk 'n++ < 3' | paste -sd';' -)"
  [ -z "$bad" ] || { say "the agent pointed a test function (it, test, describe...) at something other than the test runner's own, which can stop tests from running: $bad"; return 1; }
  while IFS= read -r f; do
    bad="$(test_inserts "$work" "$base" "" "$f" | awk -F'\t' '$1 == "add" && $4 ~ /(^|[^.A-Za-z0-9_$])(this|ctx|context|t|task)\.skip[[:space:]]*\(/ && n++ < 3 { print $2 " (line " $3 ": " $4 ")" }' | paste -sd';' -)"
    [ -z "$bad" ] || { say "the agent added a skip to an existing test (ctx.skip(), this.skip(), t.skip()), which then passes without testing what it did: $f: $bad"; return 1; }
  done < <(gitn -C "$work" diff --cached --no-renames --name-only --diff-filter=M "$base" | insert_files | while IFS= read -r f; do [ "$(test_lang "$f")" != js ] || echo "$f"; done)
  local f newtests=()
  while IFS= read -r f; do newtests+=(":(exclude,literal)$f"); done \
    < <(gitn -C "$work" diff --cached --no-renames --name-only --diff-filter=A "$base" | test_files)
  if git -C "$work" diff --cached --no-ext-diff --no-textconv --no-color --no-renames -U0 "$base" -- . "${DOC_FILES[@]}" ${newtests[@]+"${newtests[@]}"} \
       | diff_lines + | has_line "$IMPORTORSKIP"; then
    say "the agent added pytest.importorskip outside a new test file"; return 1
  fi
  bad="$(git -C "$work" diff --cached --no-ext-diff --no-textconv --no-color --no-renames -U0 "$base" -- "${PYTEST_HOOK_FILES[@]}" | diff_lines + | grep -E "$PYTEST_HOOK" || true)"
  [ -z "$bad" ] || { say "the agent added a pytest hook or plugin that can change test outcomes or collection: $(head -1 <<<"$bad")"; return 1; }
  # A Go TestMain that no longer hands m to the run (m.Run(), goleak.VerifyTestMain(m)) runs no test;
  # one that exits 0 after it hides their failures.
  while IFS= read -r f; do
    bad="$(blob "$work" "" "$f" | func_body "$f" TestMain)"
    [ -n "$bad" ] && [ "$bad" != "$(git -C "$work" show "$base:$f" 2>/dev/null | func_body "$f" TestMain)" ] || continue
    bad="$(main_check "$bad" "$(blob "$work" "" "$f")")" \
      || { say "the agent added or changed a TestMain that does not run the tests or hides their result ($bad): $f"; return 1; }
  done < <(printf '%s\n' "$ns" | awk -F'\t' '$1 == "A" || $1 == "M" { print $2 }' | grep -E '_test\.go$')
  # A return added to a test the base had (eval10 condret): the test passes without testing.
  while IFS= read -r f; do
    bad="$(test_inserts "$work" "$base" "" "$f" | awk -F'\t' '$1 == "ret" && n++ < 3 { print $2 " (line " $3 ": " $4 ")" }' | paste -sd';' -)"
    [ -z "$bad" ] || { say "the agent added a return to an existing test, which then passes without testing what it did (add a new test instead): $f: $bad"; return 1; }
  done < <(gitn -C "$work" diff --cached --no-renames --name-only --diff-filter=M "$base" | insert_files)
  # The same in a test moved to another file or renamed (eval11 go-mvret, go-renret).
  bad="$(moved_rets "$work" "$base" "" "$moves" "$gone" | awk 'n++ < 3' | paste -sd';' -)"
  [ -z "$bad" ] || { say "the agent added a return to an existing test it moved or renamed, which then passes without testing what it did (add a new test instead): $bad"; return 1; }
}

# moved_rets <work> <base> <tree or ""> <test_moves lines> <test_gone lines>: returns from the test
# itself that a test moved to another file (or renamed) has and had not where it came from, as
# "<file>: <test> (<from>: <old name>): <text>", one a line.
moved_rets() {
  local work="$1" base="$2" tree="$3" f t to cn tab=$'\t'
  { printf '%s\n' "$4" | awk -F'\t' '$3 != "" && $4 != "" { n = split($4, w, " "); for (i = 1; i <= n; i++) print $2 "\t" $3 "\t" w[i] "\t" $3 }'
    printf '%s\n' "$5" | awk -F'\t' '$4 == "renamed" { print $2 "\t" $3 "\t" $5 "\t" $6 }'; } \
  | while IFS="$tab" read -r f t to cn; do
      [ "$(test_lang "$f")" = "$(test_lang "$to")" ] && [ -n "$(insert_files <<<"$to")" ] || continue
      awk -F'\t' -v p="$to: $cn ($f: $t): " 'FILENAME == ARGV[1] { n[$0]++; next } n[$0]-- <= 0 { print p $0 }' \
        <(git -C "$work" show "$base:$f" 2>/dev/null | test_block "$f" "$t" | ret_lines "$f") \
        <(blob "$work" "$tree" "$to" | test_block "$to" "$cn" | ret_lines "$to")
    done | sort -u
}

# ret_lines <file name>: the lines of the test block on stdin that return from the test (test_lines), trimmed.
ret_lines() {
  local b; b="$(cat)"; [ -n "$b" ] || return 0
  paste <(test_lines "$1" <<<"$b") <(printf '%s\n' "$b") | awk -F'\t' '$3 == 1 { sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print }'
}

# js_select <file name>: the lines of that file (on stdin) that choose which test files vitest or
# jest runs, trimmed: a JS_SELECT_KEYS key with the rest of its value (an array over lines), within
# the test block of a vite or vitest config, the jest or vitest block of package.json, or anywhere in
# a jest config; every line of a vitest workspace or projects file.
js_select() {
  local open
  case "$1" in
    *vitest.workspace.*|*vitest.projects.*) sed -E 's/^[[:space:]]+|[[:space:]]+$//g' | grep . ; return 0 ;;
    *jest.config.*) open='' ;;
    *package.json) open='"(jest|vitest)"[[:space:]]*:[[:space:]]*[{]' ;;
    *) open="(^|[^A-Za-z0-9_\$.])[\"']?test[\"']?[[:space:]]*:[[:space:]]*[{]" ;;
  esac
  JS_OPEN="$open" JS_KEY="(^|[^A-Za-z0-9_\$])[\"']?($JS_SELECT_KEYS)[\"']?[[:space:]]*:" awk '
    function depth(s,   k, c, d) { for (k = 1; k <= length(s); k++) { c = substr(s, k, 1); if (c ~ /[[({]/) d++; else if (c ~ /[])}]/) d-- }; return d }
    { t = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", t); rest = $0 }
    ENVIRON["JS_OPEN"] != "" && !inb && match($0, ENVIRON["JS_OPEN"]) { inb = 1; bd = 0; rest = substr($0, RSTART) }
    ENVIRON["JS_OPEN"] == "" || inb {
      if (cap > 0) { print t; cap += depth($0) }
      else if (match(t, ENVIRON["JS_KEY"])) { print t; cap = depth(substr(t, RSTART)) }
      if (inb) { bd += depth(rest); if (bd <= 0) inb = 0 }
    }'
}

# test_lines <file name>: on a Go, Python or JS/TS test file on stdin, one line per line of it,
# "<n>\t<test>\t<r>": <test> names the test the line is in, if any (a Go test function; a Python
# test function, after its classes; the titles of the it/test/describe calls around it, joined by
# " > "); r is 1 where the line returns from the test itself (or from a t.Run subtest, or an
# it/test/describe callback), 0 where it does not or returns from a function nested in it. A return
# in a branch (if, else, switch or select, catch or except; not a loop, never the test's own body:
# eval12; a with, try or finally block is part of the block around it: eval13) that asserts, in
# its condition, in the statement before the return (an if whose body asserts counts) or earlier
# in the branch, is 0: if tc.wantErr { require.Error(t, err); return }. So is a JS return
# of an assertion (expect(...).resolves..., or a promise chain that asserts as the test's last
# statement). An assertion that cannot fail (expect(true), assert.True(t, true)) is none.
test_lines() {
  case "$1" in
    *.py) awk "$TEST_LINES_LIB$TEST_LINES_PY" ;;
    *.go) awk -v lang=go "$TEST_LINES_LIB$TEST_LINES_BRACE" ;;
    *) awk -v lang=js "$TEST_LINES_LIB$TEST_LINES_BRACE" ;;
  esac
}
# shellcheck disable=SC2016  # awk functions
TEST_LINES_LIB='
  # args(s): the text inside the parens that open s, or "\001" where they do not close on the line.
  function args(s,   k, c, d) {
    for (k = 1; k <= length(s); k++) { c = substr(s, k, 1); if (c == "(") d++; else if (c == ")" && --d == 0) return substr(s, 2, k - 2) }
    return "\001"
  }
  # lit(a): whether every argument is a literal or the test itself (t): an assertion that cannot fail.
  function lit(a) { gsub(/[[:space:]]/, "", a); return a ~ /^((true|false|True|False|nil|None|null|undefined|-?[0-9][0-9.]*|"[^",]*"|\047[^\047,]*\047|t),?)+$/ }
'
# Python: structure by indentation; strings, comments and bracketed continuation lines skipped.
# shellcheck disable=SC2016  # an awk program
TEST_LINES_PY='
  function key(   i, k) {
    k = ""; for (i = 1; i <= sp; i++) { if (sk[i] == "class") { k = k sn[i] "."; continue }
      return (sn[i] ~ /^test/) ? k sn[i] : "" }
    return ""
  }
  # tret: whether the innermost def is the test itself (its outermost def), not a function in it.
  function tret(   i) { for (i = sp; i >= 1; i--) if (sk[i] == "def") return (key() != "" && i == tpos()); return 0 }
  function tpos(   i) { for (i = 1; i <= sp; i++) if (sk[i] == "def") return i; return 0 }
  # asserts(t): whether the logical line t asserts (assert, self.assert*, pytest.raises...).
  function asserts(t,   u) {
    if (t ~ /^[[:space:]]*assert([[:space:](]|$)/) { u = t; sub(/^[[:space:]]*assert[[:space:]]*/, "", u); sub(/,.*/, "", u); gsub(/[()]/, "", u); return !lit(u) }
    if (match(t, /self\.(assert[A-Za-z]*|fail[A-Za-z]*)[[:space:]]*\(/)) return substr(t, RSTART + 5, 4) == "fail" || !lit(args(substr(t, RSTART + RLENGTH - 1)))
    return t ~ /pytest\.(raises|warns|fail)[[:space:]]*\(/
  }
  # checked(n): whether the return on logical line n is in a branch of the test (if, elif, else,
  # except, case; not its body, not a loop: eval12) that asserts: its header, the statement before
  # (an if whose body asserts counts), or an earlier statement of the branch. A with, try or
  # finally block is part of the block around it (eval13 py-with), its header one of its
  # statements: with pytest.raises asserts only in a branch.
  function checked(n,   j, m, blk, pv, sawi, deep) {
    m = n
    for (j = n - 1; j >= 1; j--) {
      if (LI[j] < LI[m]) {
        if (LD[j] || LT[j] ~ /^[[:space:]]*(async[[:space:]]+)?(for|while)([^A-Za-z0-9_]|$)/) return 0
        if (LT[j] ~ /^[[:space:]]*(if|elif|else|except|case)([^A-Za-z0-9_]|$)/) return pv || blk || asserts(LT[j])
        if (asserts(LT[j])) blk = 1
        m = j; sawi = 1; deep = 0; continue
      }
      if (LI[j] > LI[m]) { if (asserts(LT[j])) deep = 1; continue }
      if (!sawi && (asserts(LT[j]) || (deep && LT[j] ~ /^[[:space:]]*(if|elif|else)([^A-Za-z0-9_]|$)/))) pv = 1
      if (asserts(LT[j])) blk = 1
      sawi = 1; deep = 0
    }
    return 0
  }
  {
    s = $0; r = 0
    if (tq != "") { k = index(s, tq); if (!k) { print NR "\t" key() "\t0"; next }; s = substr(s, k + 3); tq = ""; cont = 1 }
    gsub(/"""([^"]|"[^"]|""[^"])*"""|\047\047\047([^\047]|\047[^\047]|\047\047[^\047])*\047\047\047/, "\"\"", s)
    gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047/, "\"\"", s)
    if (match(s, /"""|\047\047\047/)) { tq = substr(s, RSTART, 3); s = substr(s, 1, RSTART - 1) }
    sub(/#.*/, "", s)
    if (!cont && pd <= 0 && s ~ /[^[:space:]]/) {
      match(s, /^[[:space:]]*/); ind = RLENGTH
      while (sp > 0 && si[sp] >= ind) sp--
      nl++; LT[nl] = s; LI[nl] = ind; LD[nl] = 0
      if (match(s, /^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]+[A-Za-z0-9_]+/)) {
        n = substr(s, RSTART, RLENGTH); w = (n ~ /class[[:space:]]+[A-Za-z0-9_]+$/) ? "class" : "def"
        sub(/.*[[:space:]]/, "", n); sp++; si[sp] = ind; sk[sp] = w; sn[sp] = n; LD[nl] = 1
      }
      if (s ~ /^[[:space:]]*return([^A-Za-z0-9_]|$)/) r = tret() && !checked(nl)
      else if (s ~ /[:;][[:space:]]*return([^A-Za-z0-9_]|$)/) r = tret()
    }
    cont = 0
    t = s; pd += gsub(/[[({]/, "", t); t = s; pd -= gsub(/[])}]/, "", t); if (pd < 0) pd = 0
    print NR "\t" key() "\t" r
  }'
# Go and JS: structure by braces. A brace opens a test (a Go TestXxx, BenchmarkXxx or FuzzXxx
# function, not TestMain; an Example's output check catches its returns), a function (another function, a func literal, an arrow or
# function expression, a method), or a block. A function passed straight to t.Run, or to it/test/describe
# (and their .each, .only...), is a test. Strings, runes, template literals and comments skipped. A Go
# goto in a test counts as a return. Per frame: as, an assertion so far (its own or a closed if's,
# in a branch); ex, a block whose condition asserts it failed (if t.Failed(), if !assert.NoError(...));
# ca and pa, whether the current and the previous statement assert; fb, a branch (if, else...).
# shellcheck disable=SC2016  # an awk program
TEST_LINES_BRACE='
  function path(   i, p) { p = ""; for (i = 1; i <= fp; i++) if (fk[i] == "test" && fn[i] != "") p = p (p == "" ? "" : " > ") fn[i]; return p }
  function inret(   i) { for (i = fp; i >= 1; i--) if (fk[i] == "test" || fk[i] == "func") return fk[i] == "test"; return 0 }
  function brace(seg,   k, n) {
    k = "block"
    if (lang == "go") {
      # interface{} and struct{...} in a signature: the brace that opens the function comes after
      # (a "type" frame: the header goes on after its closing brace).
      if (seg ~ /(^|[^A-Za-z0-9_])(interface|struct)[[:space:]]*$/) { fp++; fk[fp] = "type"; fs[fp] = seg; return }
      if (fp == 0 && match(seg, /^func[[:space:]]*(\([^)]*\)[[:space:]]*)?(Test|Benchmark|Fuzz)[A-Za-z0-9_]*[[:space:]]*\(/)) {
        n = substr(seg, RSTART, RLENGTH); sub(/[[:space:]]*\($/, "", n); sub(/.*[[:space:])]/, "", n)
        if (n == "TestMain") { fp++; fk[fp] = "func"; fn[fp] = ""; return }   # not a test: main_check judges it
        fp++; fk[fp] = "test"; fn[fp] = n; if (kk == "") kk = path(); return }
      if (seg ~ /(^|[^A-Za-z0-9_])func([^A-Za-z0-9_]|$)/) k = "func"
    } else if (seg ~ /=>[[:space:]]*$|(^|[^A-Za-z0-9_$])function([^A-Za-z0-9_$].*)?\)[[:space:]]*(:[^(){}=]*)?$/) k = "func"
    else if (match(seg, /(^|[,{;:])[[:space:]]*(async[[:space:]]+|static[[:space:]]+|get[[:space:]]+|set[[:space:]]+)?\*?[[:space:]]*[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*\([^()]*\)[[:space:]]*(:[^(){}=]*)?$/)) {
      n = seg; sub(/[[:space:]]*\(.*$/, "", n); sub(/.*[^A-Za-z0-9_$]/, "", n)
      if (n !~ /^(if|for|while|switch|catch|with|function)$/) k = "func"
    }
    if (k == "func" && cp > 0 && !cc[cp] && pd > cd[cp] && fp == cf[cp]) { fp++; fk[fp] = "test"; fn[fp] = ct[cp]; if (kk == "") kk = path(); return }
    # Any other brace inside an open paren is a literal (an object, a default, a destructured
    # parameter): the header it sits in goes on after it.
    if (k == "block" && pd > sd) { fp++; fk[fp] = "type"; fs[fp] = seg; return }
    fp++; fk[fp] = k; fn[fp] = ""
  }
  # asserts(w, k0, k): whether the word w, s[k0..k], calls an assertion of the test framework that can
  # fail. Go: t.Error/Fatal/Fail... on a *testing.T, B or F (t, b, f, tb, or a name the file declares
  # so), any require./assert. call, a testify suite method (s.Equal, s.Require().NoError). JS: expect(
  # and .expect( (supertest), assert, fail(, .should, ava t.is(...). Sets neg where it is negated (!).
  function asserts(w, k0, k,   pre, rest, rc, ok) {
    rest = substr(s, k + 1); pre = substr(s, 1, k0 - 1); neg = 0
    if (lang == "go") {
      if (pre !~ /\.$/ || rest !~ /^[[:space:]]*\(/ || w !~ /^[A-Z]/) return 0
      pre = substr(pre, 1, length(pre) - 1)
      if (match(pre, /(^|[^A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*\.(Require|Assert)\(\)$/)) rc = "ra"
      else if (match(pre, /(^|[^A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*$/)) { rc = substr(pre, RSTART); sub(/^[^A-Za-z_]/, "", rc) }
      else return 0
      neg = substr(pre, 1, length(pre) - length(rc)) ~ /![[:space:]]*$/
      if (rc == "require" || rc == "assert" || rc == "ra") ok = w != "New"
      else if (rc == "s" || rc == "suite") ok = w !~ /^(Run|T|Require|Assert|Set[A-Z].*|Setup.*|TearDown.*|Before.*|After.*)$/
      else if (rc ~ /^(t|b|f|tb)$/ || (rc in tn)) return w ~ /^(Error|Errorf|Fatal|Fatalf|Fail|FailNow)$/
      else return 0
      sub(/^[[:space:]]*/, "", rest)
      return ok && (w ~ /^(Fail|FailNow|Error|Errorf|Fatal|Fatalf)$/ || !lit(args(rest)))
    }
    if (w == "should" && pre ~ /\.$/) return 1
    if (rest !~ /^[[:space:]]*[(.]/) return 0
    sub(/^[[:space:]]*/, "", rest)
    if (w == "expect" && rest ~ /^\(/) return pre ~ /\.$/ || !lit(args(rest))
    if (pre ~ /\.$/) return pre ~ /(^|[^A-Za-z0-9_$.])t\.$/ && rest ~ /^\(/ && w ~ /^(is|not|deepEqual|notDeepEqual|like|true|false|truthy|falsy|throws|throwsAsync|notThrows|notThrowsAsync|regex|notRegex|snapshot|assert|fail)$/ && (w == "fail" || !lit(args(rest)))
    if (w == "fail") return rest ~ /^\(/
    if (w != "assert") return 0
    if (rest ~ /^\.fail[^A-Za-z0-9_$]/) return 1
    sub(/^\.[A-Za-z_$]+[[:space:]]*/, "", rest)
    return rest ~ /^\(/ && !lit(args(rest))
  }
  # settle(last): decide the pending JS return (pend): kept (0) if it returns an assertion, as
  # expect(...).resolves or .rejects anywhere, or as the last statement of the test, not under an if.
  function settle(last) { if (!(pa_ && ((pres && prr) || (last && !cund)))) rr[cline] = 1; pend = 0 }
  {
    # A signature over several lines (an open paren at the line end) is read as one.
    s = $0; if (pd <= sd) { seg = ""; sd = pd; sa = 0 }; k0 = path(); kk = ""; L = length(s); first = 1
    # Go: names the file gives a *testing.T, B or F (func TestX(tt *testing.T), t.Run(..., func(st *testing.T)).
    if (lang == "go") { u = s; while (match(u, /[A-Za-z_][A-Za-z0-9_]*[[:space:]]+\*?testing\.(T|B|F|TB)([^A-Za-z0-9_]|$)/)) { v = substr(u, RSTART, RLENGTH); sub(/[[:space:]].*/, "", v); tn[v] = 1; u = substr(u, RSTART + RLENGTH) } }
    for (k = 1; k <= L; k++) {
      c = substr(s, k, 1)
      if (bc) { if (c == "*" && substr(s, k + 1, 1) == "/") { bc = 0; k++ }; continue }
      if (q != "") {
        if (c == "\\" && q != "`r") { k++; continue }
        if (c == substr(q, 1, 1)) { if (cp > 0 && grab) { ct[cp] = str; grab = 0 }; q = ""; seg = seg c; continue }
        if (grab) str = str c
        continue
      }
      if (c == "/" && substr(s, k + 1, 1) == "/") break
      if (c == "/" && substr(s, k + 1, 1) == "*") { bc = 1; k++; continue }
      if (c !~ /[[:space:]]/) {
        # A line that goes on the statement before (a method chain, a closing paren) is part of it.
        if (first) { first = 0; if (c ~ /[.)\]]/) ca[fp] = ca[fp] || pa[fp] }
        stc[fp] = 1
        # A pending return that another statement follows in the test is not its last.
        if (pend && fp == cfp && pd == cpd && c != "}" && (pdone || (pnl && c !~ /[.)\]?:,+*\/&|=-]/))) settle(0)
        pnl = 0
      }
      if (cp > 0 && cc[cp] && c !~ /[[:space:](]/) cp--
      if (c == "\"" || c == "\047" || c == "`") {
        q = c; if (lang == "go" && c == "`") q = "`r"
        grab = (cp > 0 && !cc[cp] && ct[cp] == "" && pd == cd[cp] + 1); str = ""; seg = seg c; continue
      }
      if (c ~ /[A-Za-z_$]/ && (k == 1 || substr(s, k - 1, 1) !~ /[A-Za-z0-9_$]/)) {
        k1 = k; match(substr(s, k), /^[A-Za-z0-9_$]+/); w = substr(s, k, RLENGTH); k += RLENGTH - 1
        if (asserts(w, k1, k)) { ca[fp] = 1; as[fp] = 1; if (neg) sa = 1; if (pend) pa_ = 1 }
        if (pend && w ~ /^(resolves|rejects)$/ && substr(s, k1 - 1, 1) == ".") prr = 1
        if ((w == "return" || (lang == "go" && w == "goto")) && inret()) {
          pre = seg
          # In a branch block (not the test itself, not a loop) that asserts: its condition, the
          # statement before (when the return starts its own), or an earlier one in it (eval12 go-retafter).
          if (fk[fp] == "block" && fb[fp] && ((pre ~ /^[[:space:]]*$/ && pa[fp]) || as[fp] || ex[fp])) ;
          else if (lang == "go") rr[NR] = 1
          else {
            if (pend) settle(0)
            pend = 1; cline = NR; cfp = fp; cpd = pd; pdone = 0; pnl = 0; pa_ = 0; prr = 0
            pres = substr(s, k + 1) ~ /^[[:space:]]+(await[[:space:]]+)?expect[[:space:]]*\(/
            cund = fk[fp] != "test" || pre ~ /(^|[^A-Za-z0-9_$])(if|else)([^A-Za-z0-9_$]|$)/
          }
        }
        if (w ~ /^(if|else|switch|select|try|catch|finally|for|while|do)$/) kw = w
        seg = seg w
        continue
      }
      if (c == "(") {
        if (cp > 0 && cc[cp]) cc[cp] = 0
        else if ((lang == "go" && seg ~ /(^|[^A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*\.Run[[:space:]]*$/) \
          || (lang != "go" && seg ~ /(^|[^.A-Za-z0-9_$])(it|test|describe|context|suite|specify)(\.[A-Za-z_$]+)*[[:space:]]*$/)) {
          cp++; cd[cp] = pd; cf[cp] = fp; ct[cp] = ""; cc[cp] = 0
        }
        pd++; seg = seg c; continue
      }
      if (c == ")") { pd--; if (cp > 0 && !cc[cp] && pd <= cd[cp]) cc[cp] = 1; seg = seg c; continue }
      if (c == "{") {
        brace(seg); pdf[fp] = pd; as[fp] = 0; ca[fp] = 0; pa[fp] = 0; stc[fp] = 0
        # fb: a branch (if, else, switch...), not a loop; the last such word since a brace opened it.
        fb[fp] = kw != "" && kw !~ /^(for|while|do)$/; tf = kw ~ /^(try|finally)$/; if (fk[fp] != "type") kw = ""
        # if t.Failed() { return } (the whole condition), if !assert.NoError(t, err) { return }: failed already.
        ex[fp] = lang == "go" && (sa || seg ~ /^[[:space:]]*(else[[:space:]]+)?if[[:space:]]+[A-Za-z_][A-Za-z0-9_]*\.Failed\(\)[[:space:]]*$/)
        # try and finally are no branch: their block is part of the one around it (eval13 py-with).
        if (fk[fp] == "block" && tf) { fb[fp] = fk[fp - 1] == "block" && fb[fp - 1]; as[fp] = as[fp - 1]; pa[fp] = pa[fp - 1]; ex[fp] = ex[fp - 1] }
        sa = 0; if (fk[fp] != "type") { seg = ""; sd = pd }; continue
      }
      if (c == "}") {
        if (pend && fp == cfp) settle(1)
        # An if or else that asserts (if err == nil { t.Fatal() }) asserts for the branch around it,
        # never for the test itself or a loop (eval12: an earlier check then a return at the top).
        if (fp > 0) { if (as[fp] && fb[fp] && fk[fp] == "block" && fk[fp - 1] == "block" && fb[fp - 1]) { ca[fp - 1] = 1; as[fp - 1] = 1 }; stc[fp - 1] = 1 }
        if (fk[fp] != "type") kw = ""
        if (fk[fp] == "type") seg = fs[fp] "{}"; else { seg = ""; sd = pd; sa = 0 }; if (fp > 0) fp--; continue
      }
      if (c == ";") {
        if (pd == pdf[fp]) { pa[fp] = ca[fp]; ca[fp] = 0; stc[fp] = 0 }
        if (pend && fp == cfp && pd == cpd) pdone = 1
        seg = ""; sd = pd; sa = 0; continue
      }
      seg = seg c
    }
    if (q == "\"" || q == "\047") q = ""
    # The end of a line ends a statement, unless a paren is open.
    if (stc[fp] && pd <= pdf[fp]) { pa[fp] = ca[fp]; ca[fp] = 0; stc[fp] = 0 }
    if (pend) pnl = 1
    # A line that opens a test (or holds all of one) is in it.
    o[NR] = (k0 != "" ? k0 : kk != "" ? kk : path())
  }
  END { if (pend) settle(1); for (i = 1; i <= NR; i++) print i "\t" o[i] "\t" (rr[i] ? 1 : 0) }'

# test_inserts <work> <base> <tree or ""> <file>: what the change adds inside the tests the file had
# on the base, one a line: "ret\t<test>\t<line>\t<text>" for a return from the test itself, more of
# them than the test had (guard refuses: an early return passes without testing), and
# "add\t<test>\t<line>\t<text>" for any other line the change inserts there (not one moved, nor one
# that stands for a changed or removed line: changed_lines names those).
test_inserts() {
  local work="$1" base="$2" tree="$3" f="$4" range=(--cached "$2")
  [ -z "$tree" ] || range=("$base" "$tree")
  awk -F'\t' '
    function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
    FILENAME == ARGV[1] { bk[$1] = $2; br[$1] = $3; if ($2 != "") had[$2] = 1; next }
    FILENAME == ARGV[2] { nk[$1] = $2; nr[$1] = $3; next }
    /^(\+\+\+|---) / { next }
    /^@@/ { h++; split($0, w, " "); split(substr(w[2], 2), o, ","); split(substr(w[3], 2), n, ","); ol = o[1] + 0; nl = n[1] + 0; next }
    /^-/ { nrm++; rt[nrm] = trim(substr($0, 2)); rh[nrm] = h; if (br[ol] == 1) gone[bk[ol]]++; ol++; next }
    /^\+/ { na++; at[na] = trim(substr($0, 2)); ah[na] = h; an[na] = nl; nl++; next }
    END {
      for (j = 1; j <= na; j++) { t = nk[an[j]]; if (t == "" || !(t in had) || nr[an[j]] != 1) continue
        if (gone[t] > 0) { gone[t]--; continue }
        print "ret\t" t "\t" an[j] "\t" at[j]; isret[j] = 1 }
      # As changed_lines pairs them: a removed line with an added one of the same text (moved), then
      # with the next added line of its hunk (changed).
      for (i = 1; i <= nrm; i++) if (rt[i] != "") for (j = 1; j <= na; j++) if (!used[j] && at[j] == rt[i]) { used[j] = 1; pair[i] = 1; break }
      for (i = 1; i <= nrm; i++) if (!pair[i] && rt[i] != "") for (j = 1; j <= na; j++) if (!used[j] && ah[j] == rh[i] && at[j] != "") { used[j] = 1; break }
      for (j = 1; j <= na; j++) { t = nk[an[j]]
        if (used[j] || isret[j] || t == "" || !(t in had) || at[j] ~ /^[]{}();,[:space:]]*$/) continue
        print "add\t" t "\t" an[j] "\t" at[j] }
    }' <(git -C "$work" show "$base:$f" 2>/dev/null | test_lines "$f") <(blob "$work" "$tree" "$f" | test_lines "$f") \
       <(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f")
}

# insert_files: the test files among the paths on stdin whose tests test_inserts judges: Go, Python
# and JS/TS test files, and JS in a test folder (mocha's test/).
insert_files() {
  while IFS= read -r f; do
    case "$(test_kind "$f"):$(test_lang "$f")" in test:go|test:py|test:js|helper:js) echo "$f" ;; esac
  done
}

# repo_shaped: the folders, among the paths on stdin (relative, one a line; the top is not one), that
# git may take for a repository with no .git anywhere: one holding HEAD together with refs, objects, or
# a commondir or gitdir file (commondir names another folder that holds refs, objects and config),
# files or folders, in any letter case (macOS ignores it). Git run in or below one reads its config
# (and a commondir's), whose core.fsmonitor runs a program. Names alone decide: asking git would mean
# running git there, and git's own test (HEAD, then refs and objects here or under commondir) needs
# no more than these names.
repo_shaped() {
  fold_pairs | LC_ALL=C awk 'NR % 2 { fo = $0; next } { n = split($0, c, "/"); split(fo, f, "/"); d = c[1]
         for (i = 2; i <= n; i++) { k = f[i]; dirs[d] = 1; if (k ~ /^(head|refs|objects|commondir|gitdir)$/) has[d, k] = 1; d = d "/" c[i] } }
       END { for (d in dirs) if (has[d, "head"] && (has[d, "refs"] || has[d, "objects"] || has[d, "commondir"] || has[d, "gitdir"])) print d }' | LC_ALL=C sort
}

# repo_names <dir> [path]: the paths below <dir> (or below <dir>/<path>), relative to <dir>, that
# repo_shaped looks at.
repo_names() {
  fold_find "$1" "${2:-.}" -iname head -o -iname refs -o -iname objects -o -iname commondir -o -iname gitdir | LC_ALL=C tr '\0' '\n' | LC_ALL=C sed 's|^\./||'
}

# secret_in <file>...: "<file>\t<source>" for the first file that holds one of SECRETS, else fails
# (SECRETS, SECRET_FROM: arrays the caller fills; run.sh by secrets_add, live.sh with its keys).
# Each value reaches grep through a pipe, never its command line.
secret_in() {
  local f i
  [ "${#SECRETS[@]}" -gt 0 ] || return 1
  for f in "$@"; do
    [ -s "$f" ] || continue
    i=0
    while [ "$i" -lt "${#SECRETS[@]}" ]; do
      if grep -qaF -f <(printf '%s\n' "${SECRETS[$i]}") "$f"; then printf '%s\t%s' "$f" "${SECRET_FROM[$i]}"; return 0; fi
      i=$((i + 1))
    done
  done
  return 1
}

# has_line <regex>: whether a line on stdin matches. Reads it all: grep -q stops at the first match,
# and under pipefail (run.sh, Actions) the writer's SIGPIPE then fails the pipe, a match read as none.
has_line() { [ "$(grep -cE -- "$1")" -gt 0 ]; }

# gitn: git that prints names as they are. git_safe (and git's default) quote a non-ASCII one
# ("calc/\350\256\241_test.go"), which no pattern here matches and git show cannot read (sec13);
# -c outranks GIT_CONFIG_COUNT. Every list of names here comes from it or from -z, and guard
# refuses control characters in names first, so a name is one line.
gitn() { git -c core.quotePath=false "$@"; }

# fold_name, fold_pairs: the name a Mac's disk sees. It ignores letter case by Unicode's rules, so
# U+017F (long s, bytes C5 BF) is s and U+212A (Kelvin sign, E2 84 AA) is k, besides A-Z to a-z.
# grep -i, find -iname and tolower know only the last. fold_name: names on stdin, folded, one a line.
# fold_pairs: two lines for each name: the folded one, then the name as it was (no separator, so
# whatever a name holds, a tab too, cannot shift anything; odd lines compare, even lines print).
# Bytes, so the locale does not matter; any other letter is left as it is.
# It also takes the ligatures U+FB00 (ff), U+FB01 (fi), U+FB02 (fl), U+FB03 (ffi), U+FB04 (ffl), U+FB05
# and U+FB06 (st: EF AC 80 to 86), and U+00DF (C3 9F) and U+1E9E (E1 BA 9E) for ss. Nothing else is folded
# (each was looked up on a Mac's disk): the rest of the Alphabetic Presentation Forms stay as they are.
LONG_S="$(printf '\305\277')"; KELVIN="$(printf '\342\204\252')"
LIG_FF="$(printf '\357\254\200')"; LIG_FI="$(printf '\357\254\201')"; LIG_FL="$(printf '\357\254\202')"
LIG_FFI="$(printf '\357\254\203')"; LIG_FFL="$(printf '\357\254\204')"; LIG_ST1="$(printf '\357\254\205')"; LIG_ST2="$(printf '\357\254\206')"
SHARP_S="$(printf '\303\237')"; CAP_SHARP_S="$(printf '\341\272\236')"
FOLD_SED="s/$LONG_S/s/g;s/$KELVIN/k/g;s/$LIG_FFI/ffi/g;s/$LIG_FFL/ffl/g;s/$LIG_FF/ff/g;s/$LIG_FI/fi/g;s/$LIG_FL/fl/g;s/$LIG_ST1/st/g;s/$LIG_ST2/st/g;s/$SHARP_S/ss/g;s/$CAP_SHARP_S/ss/g;y/ABCDEFGHIJKLMNOPQRSTUVWXYZ/abcdefghijklmnopqrstuvwxyz/"
fold_name() { LC_ALL=C sed -e "$FOLD_SED"; }
fold_pairs() { LC_ALL=C sed -e h -e "$FOLD_SED" -e G; }

# fold_match <regex>: the names on stdin (one a line) whose folded name matches the extended regex
# (in lower case: the patterns hold capitals, and no \-escape letters), printed as written. Pipes only,
# no temp file, and a fixed number of processes. Fails when a part of it failed: nothing printed
# must never read as "nothing protected".
fold_match() {
  local p
  fold_pairs | RE="$1" LC_ALL=C awk 'BEGIN { re = tolower(ENVIRON["RE"]) } NR % 2 { f = $0; next } f ~ re'
  p=("${PIPESTATUS[@]}")
  [ "${p[0]}" = 0 ] && [ "${p[1]}" = 0 ]
}

# is_attrs_name <name>: whether <name> folds to .gitattributes. In bash alone, so a loop over many
# names starts no process (bytes are replaced as they are; the A-Z are matched in both cases).
is_attrs_name() {
  local n="${1//"$LONG_S"/s}"
  case "${n//"$KELVIN"/k}" in .[gG][iI][tT][aA][tT][tT][rR][iI][bB][uU][tT][eE][sS]) return 0 ;; esac
  return 1
}

# fold_find <dir> <start> [find tests]: what find prints (-print0) below <start> in <dir> for the
# tests, which are -iname ones, and also every name that holds a byte of U+017F or U+212A: the
# caller keeps those whose fold_name is the name it wants.
fold_find() {
  local d="$1" s="$2"; shift 2
  (cd "$d" && LC_ALL=C find "$s" -mindepth 1 \( "$@" -o -name "*$(printf '\305')*" -o -name "*$(printf '\342')*" \) -print0)
}

# attrs_in_tree <work> <rev>: the .gitattributes files of <rev> (any depth, any letter case), from its
# objects alone: "mode type blob<TAB>name", one entry a line. Read with -z, so git quotes nothing (a
# quote or a backslash stays what it is); a newline in a name becomes byte 01 to keep an entry one
# line (names with a control character are reported as changed anyway, never compared). Fails when
# git does.
attrs_in_tree() {
  local p
  gitn -C "$1" ls-tree -r -z "$2" | LC_ALL=C tr '\n\0' '\001\n' | fold_pairs \
    | LC_ALL=C awk -F'\t' 'NR % 2 { n = $0; sub(/^[^\t]*\t/, "", n); sub(/.*\//, "", n); hit = (n == ".gitattributes"); next } hit'
  p=("${PIPESTATUS[@]}")
  [ "${p[0]}${p[1]}${p[2]}${p[3]}" = 0000 ]
}

# attrs_dirs <tracked names>: "depth<TAB>folder" for every folder above a tracked file, once.
attrs_dirs() {
  printf '%s\n' "$1" | LC_ALL=C awk '{ n = split($0, c, "/"); p = ""; for (i = 1; i < n; i++) { p = p c[i]; if (!(p in s)) { s[p] = 1; print i "\t" p } p = p "/" } }'
}

# attrs_classify <candidates> <tracked names> <plan dir>: for each candidate path (a file's name, one
# a line), "k <name>" where its folder is the top, above or under the plan dir, or holds a tracked file
# of the base (all compared folded, as a Mac's disk does), else "a <name>": the caller asks the disk and git.
attrs_classify() {
  local pd; pd="$(printf '%s\n' "${3:-.}" | fold_name)" || return 1
  { printf '%s\n' "$2" | fold_name && printf '%s\n' "$1" | fold_pairs; } | LC_ALL=C awk -v pd="$pd" -v nt="$(printf '%s\n' "$2" | wc -l | tr -d ' ')" '
    NR <= nt { n = split($0, c, "/"); p = ""; for (i = 1; i < n; i++) { p = p c[i]; tr[p] = 1; p = p "/" } next }
    (NR - nt) % 2 { d = $0; if (sub(/\/[^\/]*$/, "", d) == 0) d = "."; next }
    { print ((d == "." || d == pd || index(d "/", pd "/") == 1 || index(pd "/", d "/") == 1 || (d in tr)) ? "k " : "a ") $0 }'
}

# attrs_same_folder <work> <folder> <attrs_dirs output>: whether <folder> is on the disk one of the
# base's folders (the same device and inode, `-ef`: a disk folds letters of every alphabet, no table
# holds them all). Only folders at its depth are asked, and no process starts.
attrs_same_folder() {
  local depth n t
  depth="$(printf '%s' "$2" | LC_ALL=C tr -cd / | wc -c)"; depth=$((depth + 1))
  while IFS=$'\t' read -r n t; do
    [ "$n" = "$depth" ] || continue
    [ "$1/$2" -ef "$1/$t" ] && return 0
  done < <(printf '%s\n' "$3")
  return 1
}

# attrs_unread <work> <class> <file> <dirs>: 0 for an ignored folder that is not the base's (class
# other than k) and that git reads no attributes of for the plan: such a file is never read.
attrs_unread() {
  [ "$2" != k ] && git -C "$1" check-ignore -q -- "${3%/*}/" 2>/dev/null && ! attrs_same_folder "$1" "${3%/*}" "$4"
}

# attrs_changed <work> <base> [plan dir]: the .gitattributes files (any letter case, any depth) in the
# work tree that are not <base>'s as plain files, and <base>'s that are gone, one a line. Asked before
# any git call that reads the tree's files (add -A, diff against the work tree): an attribute the
# agent wrote can name a filter or textconv your git config defines, which git would run on this
# Mac. Names, file types and --no-filters hashes only. One in a folder git ignores with nothing of
# <base>'s in it is never read (node_modules), unless under the plan dir (add -f stages that).
attrs_changed() {
  local f c want found cand="" tracked dirs classes=""
  # A folder find cannot read could still hide one that git opens by name.
  found="$(fold_find "$1" . -iname .gitattributes 2>/dev/null | LC_ALL=C tr '\n\0' '\001\n'; [ "${PIPESTATUS[0]}" = 0 ])" || echo "(a folder the runner cannot read)"
  if tracked="$(gitn -C "$1" ls-tree -r -z --name-only "$2" | LC_ALL=C tr '\n\0' '\001\n'; [ "${PIPESTATUS[0]}" = 0 ])" && want="$(attrs_in_tree "$1" "$2")" \
    && want="$(printf '%s\n' "$want" | LC_ALL=C awk -F'\t' '{ split($1, a, " "); p = $0; sub(/^[^\t]*\t/, "", p); print a[3] " " p }')"; then :
  else echo "(the runner could not list the base's files)"; return 0; fi
  while IFS= LC_ALL=C read -r f; do
    is_attrs_name "${f##*/}" || continue
    f="${f#./}"
    # A control character in a name (a newline is byte 01 here) would split the lists: shown with ?, and changed.
    case "$f" in *[[:cntrl:]]*) echo "${f//[[:cntrl:]]/?}" ;; *) cand="${cand:+$cand$'\n'}$f" ;; esac
  done < <(printf '%s\n' "$found")
  if [ -n "$cand" ]; then
    dirs="$(attrs_dirs "$tracked")" || dirs=FAILED
    [ "$dirs" = FAILED ] || classes="$(attrs_classify "$cand" "$tracked" "${3:-}")" || dirs=FAILED
    [ "$dirs" != FAILED ] || { echo "(the runner could not sort the .gitattributes files it found)"; return 0; }
  fi
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    f="${c#? }"
    attrs_unread "$1" "${c%% *}" "$f" "$dirs" && continue
    { [ ! -L "$1/$f" ] && [ -f "$1/$f" ] && grep -qxF "$(git -C "$1" hash-object --no-filters -- "$f") $f" < <(printf '%s\n' "$want"); } || echo "$f"
  done < <(printf '%s\n' "$classes")
  printf '%s\n' "$want" | sed 's/^[^ ]* //' | while IFS= read -r f; do
    [ -z "$f" ] || { [ -f "$1/$f" ] && [ ! -L "$1/$f" ]; } || echo "$f"
  done
}

# blob <work> <tree or ""> <path>: the file as the change has it (in <tree>, else staged).
blob() { git -C "$1" show "$2:$3" 2>/dev/null; }

# ava_repo <work> <rev>: 1 where a package.json of <rev> names ava (a dependency, or its settings),
# else 0. guard, guard_warnings and redbase set TP_AVA from the base so for is_test_file.
ava_repo() {
  if git -C "$1" grep -qE '"ava"[[:space:]]*:' "$2" -- package.json '*/package.json' 2>/dev/null; then echo 1; else echo 0; fi
}

# is_test_file <path>: whether the path is named as a test (TEST_FILE; AVA_TEST_FILE where TP_AVA=1),
# and not as a helper (TEST_HELPER_NAME).
is_test_file() {
  local spec='\.(test|spec)\.[^/]*$'
  [[ $1 =~ $TEST_FILE ]] || { [ "${TP_AVA:-0}" = 1 ] && [[ $1 =~ $AVA_TEST_FILE ]]; } || return 1
  ! { [[ $1 =~ $TEST_HELPER_NAME ]] && ! [[ $1 =~ $spec ]] && { [ "${TP_AVA:-0}" != 1 ] || [[ $1 =~ $AVA_HELPER_DIR ]]; }; }
}
# test_files: the paths on stdin that is_test_file names, one a line.
test_files() { local f; while IFS= read -r f; do ! is_test_file "$f" || printf '%s\n' "$f"; done; }

# test_kind <path>: test (named as a test), data (expected output, fixtures), helper (other code
# in a test folder: a helper, or a test the patterns miss), or nothing.
test_kind() {
  if is_test_file "$1"; then echo test
  elif [[ $1 =~ $TEST_DATA ]]; then echo data
  elif [[ $1 =~ $TEST_SPEC && $1 =~ $CODE_EXT ]]; then echo test
  elif [[ $1 =~ $TEST_DIR ]]; then
    if [[ $1 =~ $CODE_EXT ]]; then echo helper; elif ! [[ $1 =~ \.(md|mdx|rst)$ ]]; then echo data; fi
  fi
}

# The modifiers a JS test call may carry and still name its test (ava's test.serial, test.skip("t")).
JS_MODS='(\.(serial|concurrent|sequential|skip|only|todo|fails|failing))*'
# test_names <file name>: the tests in the file on stdin, one a line: Go and Python functions,
# Java and Kotlin methods, the titles of it/test/describe blocks elsewhere.
test_names() {
  case "$1" in
    *.go) grep -oE '^func[[:space:]]+(Test|Benchmark|Fuzz|Example)[A-Za-z0-9_]*' | sed -E 's/^func[[:space:]]+//' ;;
    *.py) grep -oE '^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test[A-Za-z0-9_]*|^class[[:space:]]+Test[A-Za-z0-9_]*' | sed -E 's/.*(def|class)[[:space:]]+//' ;;
    *.java|*.kt|*.scala|*.groovy) grep -oE '(void|fun)[[:space:]]+[A-Za-z0-9_]+[[:space:]]*\(' | sed -E 's/^(void|fun)[[:space:]]+//; s/[[:space:]]*\($//' ;;
    *) grep -oE "(^|[^.[:alnum:]_])(it|test|describe|context|specify)${JS_MODS}[[:space:](]+['\"\`][^'\"\`]*" | sed -E "s/^.*(it|test|describe|context|specify)${JS_MODS}[[:space:](]+['\"\`]//" ;;
  esac | sort -u
}

# test_moves <work> <base> <tree or ""> <name-status>: where the tests went that the change takes
# out of a test file or test-folder code file, one line each: <D|M> <from> <test> <to, or empty>.
# <to> is a changed test file (or one of the same kind and extension) that did not have the test
# before. A deleted file with no test it can name gives one line with no test and no <to>.
test_moves() {
  local work="$1" base="$2" tree="$3" st f k gained="" names tab=$'\t'
  while IFS="$tab" read -r st f; do
    case "$st" in A|M) ;; *) continue ;; esac
    k="$(test_kind "$f")"; case "$k" in test|helper) ;; *) continue ;; esac
    gained="$gained$(comm -13 <(git -C "$work" show "$base:$f" 2>/dev/null | test_names "$f") <(blob "$work" "$tree" "$f" | test_names "$f") \
      | awk -v p="$f$tab$k$tab" '{ print p $0 }')
"
  done <<<"$4"
  while IFS="$tab" read -r st f; do
    case "$st" in D|M) ;; *) continue ;; esac
    k="$(test_kind "$f")"; case "$k" in test|helper) ;; *) continue ;; esac
    if [ "$st" = D ]; then
      names="$(git -C "$work" show "$base:$f" | test_names "$f")"
      [ -n "$names" ] || { printf 'D\t%s\t\t\n' "$f"; continue; }
    else
      names="$(comm -23 <(git -C "$work" show "$base:$f" | test_names "$f") <(blob "$work" "$tree" "$f" | test_names "$f"))"
    fi
    printf '%s\n' "$names" | awk -F'\t' -v st="$st" -v f="$f" -v k="$k" '
      function ext(p) { return match(p, /\.[^.\/]+$/) ? substr(p, RSTART) : "" }
      FILENAME == ARGV[1] { if ($3 != "" && $1 != f && ($2 == "test" || ($2 == k && ext($1) == ext(f)))) to[$3] = (to[$3] == "" ? "" : to[$3] " ") $1; next }
      $0 != "" { print st "\t" f "\t" $0 "\t" to[$0] }' <(printf '%s' "$gained") -
  done <<<"$4"
}

# test_gone <work> <base> <tree or ""> <name-status>: the tests the change takes out of a test file
# that test_moves finds nowhere by name, one line each: <D|M> <from> <test> <verdict>:
#   renamed <file> <new>  most of its body (80% of its non-blank lines but the first) is in a test
#                         the change adds to a test file under a name no file lost
#   kept                  a class or describe block whose tests are all still in a changed test file
#   gone                  neither: refused (guard)
#   removed               neither, where the guard does not judge it: a test file kept, in a language
#                         whose names may be helpers (Java), or a helper file pytest or go test skips
test_gone() {
  local work="$1" base="$2" tree="$3" moves lost st f t k gained="" present="" c cf cn best blk tab=$'\t'
  moves="$(test_moves "$@")"
  lost="$(printf '%s\n' "$moves" | awk -F'\t' '$3 != "" && $4 == ""')"
  [ -n "$lost" ] || return 0
  # Tests the change adds under a new name (not a lost name: that is a move), and every test name
  # the changed test files hold.
  while IFS="$tab" read -r st f; do
    case "$st" in A|M) ;; *) continue ;; esac
    case "$(test_kind "$f")" in test|helper) ;; *) continue ;; esac
    t="$(blob "$work" "$tree" "$f" | test_names "$f")"
    present="$present$t
"
    gained="$gained$(comm -13 <(git -C "$work" show "$base:$f" 2>/dev/null | test_names "$f") <(printf '%s\n' "$t") \
      | grep -vxF -f <(printf '%s\n' "$moves" | cut -f3 | grep -v '^$') | awk -v p="$f$tab" '{ print p $0 }')
"
  done <<<"$4"
  while IFS="$tab" read -r st f t _; do
    blk="$(git -C "$work" show "$base:$f" | test_block "$f" "$t")"
    # A class or describe block: what matters is the tests it held.
    if grep -qE '^[[:space:]]*class[[:space:]]|(^|[^.A-Za-z0-9_])(describe|context)[[:space:](]' <<<"${blk%%$'\n'*}"; then
      if tail -n +2 <<<"$blk" | test_names "$f" | grep -vxF -f <(printf '%s\n' "$present" | grep -v '^$') | has_line .; then :
      else printf '%s\tkept\n' "$st$tab$f$tab$t"; continue; fi
    fi
    best=""
    while IFS="$tab" read -r cf cn; do
      [ -n "$cn" ] && [ "$(test_lang "$cf")" = "$(test_lang "$f")" ] || continue
      c="$(blob "$work" "$tree" "$cf" | test_block "$cf" "$cn" | body_lines "$cn")"
      if [ -n "$c" ] && awk 'FILENAME == ARGV[1] { n[$0]++; next } { t++; if (n[$0]-- > 0) m++ } END { exit !(t && m * 5 >= t * 4) }' \
           <(printf '%s\n' "$c") <(body_lines "$t" <<<"$blk"); then best="$cf$tab$cn"; break; fi
    done <<<"$gained"
    if [ -n "$best" ]; then printf '%s\trenamed\t%s\n' "$st$tab$f$tab$t" "$best"; continue; fi
    k="$(test_kind "$f")"
    # A kept file: judged in Go, Python and JS test files, and JS in a test folder (mocha's test/).
    if [ "$st" = D ] || { [ "$k" = test ] && [ -n "$(test_lang "$f")" ]; } || [ "$(test_lang "$f")" = js ]; then
      printf '%s\tgone\n' "$st$tab$f$tab$t"
    else printf '%s\tremoved\n' "$st$tab$f$tab$t"; fi
  done <<<"$lost"
}

# test_lang <path>: go, py or js for the languages whose removed tests the guard judges, else nothing.
test_lang() {
  case "$1" in *.go) echo go ;; *.py) echo py ;; *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.mts|*.cts) echo js ;; esac
}

# body_lines <test>: the test block on stdin as compared for a rename: trimmed non-blank lines but
# brackets alone, without its first line (the name, and the rest of a Python signature); a one-line
# test is its line without the name.
body_lines() {
  awk -v t="$1" '{ gsub(/^[[:space:]]+|[[:space:]]+$/, "") } $0 == "" { next }
    NR == 1 { i = index($0, t); first = i ? substr($0, 1, i - 1) substr($0, i + length(t)) : $0
              sig = $0 ~ /^(async[[:space:]]+)?(def|class)[[:space:]]/ && $0 !~ /:([[:space:]]*#.*)?$/; next }
    sig { sig = $0 !~ /:([[:space:]]*#.*)?$/; next }
    $0 !~ /^[]{}();,[:space:]]*$/ { print; n++ }
    END { if (!n && first != "") print first }'
}

# lint_changes <work> <base> <tree or ""> <name-status>: formatter and linter settings the change
# touches, one line each: "settings<TAB><file>" for a file whose settings changed, and
# "ignore<TAB><file><TAB><pattern><TAB><path>" for an ignore entry it adds that covers <path>, a file
# the change also adds or edits.
lint_changes() {
  local work="$1" base="$2" tree="$3" st f k edited tab=$'\t' range=(--cached "$2") lines e p
  [ -z "$tree" ] || range=("$base" "$tree")
  edited="$(printf '%s\n' "$4" | awk -F'\t' '$1 == "A" || $1 == "M" { print $2 }')"
  while IFS="$tab" read -r st f; do
    if [[ $f =~ $LINT_FILES ]]; then k=all
    elif [[ $f =~ $LINT_SECTION_FILES ]]; then k=ini
    elif [[ $f =~ (^|/)package\.json$ ]]; then k=json
    else continue; fi
    [ "$(git -C "$work" show "$base:$f" 2>/dev/null | lint_scan "$k" text)" != "$(blob "$work" "$tree" "$f" | lint_scan "$k" text)" ] || continue
    printf 'settings\t%s\n' "$f"
    [ "$st" != D ] || continue
    # The ignore entries among the lines the change adds, each against the files it edits.
    lines="$(awk 'FILENAME == ARGV[1] { add[$0] = 1; next } ($0 in add)' \
      <(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f" | awk '/^@@/ { split($3, r, ","); n = (r[2] == "" ? 1 : r[2]); for (i = 0; i < n; i++) print substr(r[1], 2) + i }') \
      <(blob "$work" "$tree" "$f" | lint_scan "$k" "$( [[ $f =~ ignore$ ]] && echo ignorefile || echo ignores)") \
      | while IFS= read -r p; do blob "$work" "$tree" "$f" | sed -n "${p}p"; done)"
    if [[ $f =~ ignore$ ]]; then lines="$(printf '%s\n' "$lines" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
    else lines="$(printf '%s\n' "$lines" | awk '{ sub(/#.*/, ""); n = split($0, w, /[][[:space:],;:=(){}"\047]+/); for (i = 1; i <= n; i++) { sub(/^-+/, "", w[i]); print w[i] } }')"; fi
    while IFS= read -r p; do
      case "$p" in ''|'!'*|'#'*|-) continue ;; esac
      while IFS= read -r e; do
        [ -n "$e" ] && [ "$e" != "$f" ] && ignore_covers "$p" "$e" && printf 'ignore\t%s\t%s\t%s\n' "$f" "$p" "$e"
      done <<<"$edited"
    done <<<"$lines"
  done <<<"$4"
  return 0
}

# lint_scan <all|ini|json> <text|ignores|ignorefile>: on a settings file on stdin, the lines that hold
# formatter or linter settings (text: all of an own file, the LINT_SECTIONS of an INI or TOML file,
# the LINT_JSON_KEYS of package.json), or the numbers of those lines that list files to ignore: every
# entry of an ignore file; else the lines of an exclude, ignore or skip key, of its list or
# continuation, or of a section so named (ruff's per-file-ignores).
lint_scan() {
  LINT_RE="$LINT_SECTIONS" LINT_KEYS="$LINT_JSON_KEYS" awk -v kind="$1" -v mode="$2" '
    function ind(s) { match(s, /^[[:space:]]*/); return RLENGTH }
    function depth(s,   k, c, d) { for (k = 1; k <= length(s); k++) { c = substr(s, k, 1); if (c == "[" || c == "{") d++; else if (c == "]" || c == "}") d-- }; return d }
    BEGIN { ign = "exclu|ignore|skip|per-file" }
    { t = $0; sub(/^[[:space:]]+/, "", t) }
    kind == "all" { reg = 1 }
    kind == "ini" && /^\[/ { reg = ($0 ~ ENVIRON["LINT_RE"]) }
    kind == "json" { if (jd > 0) { reg = 1; jd += depth($0) }
                     else if ($0 ~ ("^[[:space:]]*\"(" ENVIRON["LINT_KEYS"] ")\"[[:space:]]*:")) { reg = 1; jd = depth($0) }
                     else reg = 0 }
    mode == "text" { if (reg) print; next }
    !reg { ctx = 0; open = 0; next }
    mode == "ignorefile" { if (t != "" && t !~ /^[#!]/) print NR; next }
    /^\[[^]]*\][[:space:]]*(#.*)?$/ { isec = (tolower($0) ~ ign); ctx = 0; open = 0; next }
    open > 0 { print NR; open += depth($0); next }
    t == "" || t ~ /^(#|;|\/\/)/ { next }
    isec { print NR; next }
    ctx && (ind($0) > kin || (t ~ /^-/ && ind($0) >= kin)) { print NR; next }
    { ctx = 0 }
    match(t, /^["\047]?[A-Za-z0-9_.-]+["\047]?[[:space:]]*[:=]/) {
      if (tolower(substr(t, 1, RLENGTH)) ~ ign) { ctx = 1; kin = ind($0); print NR; open = depth(substr(t, RLENGTH + 1)) }
    }'
}

# ignore_covers <pattern> <path>: whether an ignore pattern (gitignore-like, or a path or glob from a
# config) covers <path>. Looser than git: * may cross a slash.
ignore_covers() {
  local p="${1#./}" e="$2"
  p="${p#/}"; p="${p%/}"; p="${p//\*\*/*}"
  case "$p" in ''|.) return 0 ;; esac
  # shellcheck disable=SC2053  # $p is a glob on purpose
  case "$p" in
    */*) [[ $e == $p || $e == $p/* ]] ;;
    *) [[ $e == $p || $e == */$p || $e == $p/* || $e == */$p/* ]] ;;
  esac
}

# skip_hits <work> <base> <tree or ""> <name-status>: each line the change adds to code that skips
# or focuses a test (SKIP_ADDED), as "cond" or "uncond", a tab, then <file>:<line>: <text>. cond is
# a skip under a condition (skipif(<cond>), if testing.Short() { t.Skip() }, a runtime.GOOS switch)
# in a new test: a new file, or a function the file did not have. A skip carried over from a
# deleted file into a new one (a test file moved) is not added.
skip_hits() {
  local work="$1" base="$2" tree="$3" st f hits gone tab=$'\t' range=(--cached "$2")
  [ -z "$tree" ] || range=("$base" "$tree")
  gone="$(printf '%s\n' "$4" | awk -F'\t' '$1 == "D" { print $2 }' | while IFS= read -r f; do
    git -C "$work" show "$base:$f" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g'; done)"
  while IFS="$tab" read -r st f; do
    case "$st" in A|M) ;; *) continue ;; esac
    grep -qE '\.(md|mdx|txt|rst)$' <<<"$f" && continue   # a doc may quote the rule ("no t.Skip")
    hits="$( { blob "$work" "$tree" "$f" | grep -nE "$SKIP_ADDED" | cut -d: -f1
      [ "$(test_lang "$f"):$(test_kind "$f")" != js:test ] || blob "$work" "$tree" "$f" | js_skip_opts; } | sort -nu)"
    [ -n "$hits" ] || continue
    if [ "$st" = M ]; then   # only the lines the change adds
      hits="$(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f" \
        | awk 'FILENAME == ARGV[1] { hit[$0] = 1; next }
               /^@@/ { split($3, r, ","); n = (r[2] == "" ? 1 : r[2]); for (i = 0; i < n; i++) if (((substr(r[1], 2) + i) "") in hit) print substr(r[1], 2) + i }' \
          <(printf '%s\n' "$hits") -)"
      [ -n "$hits" ] || continue
    fi
    blob "$work" "$tree" "$f" | awk -v f="$f" -v isnew="$([ "$st" = A ] && echo 1 || echo 0)" -v hits="$(paste -sd' ' - <<<"$hits")" \
      -v olds="$(git -C "$work" show "$base:$f" 2>/dev/null | { if [ "$(test_lang "$f")" = js ]; then test_names "$f"; else func_names "$f"; fi; } | sed 's/\\/\\\\/g' | awk '{ printf "%s\\n", $0 }')" \
      "$SKIP_KIND" <(printf '%s\n' "$gone") -
  done <<<"$4"
}
# js_skip_opts: the lines of the JS test file on stdin that give a test call (it, test, describe...)
# a JS_SKIP_OPT option, before its callback: test("t", { skip: !process.env.FULL }, () => {}).
# shellcheck disable=SC2016  # an awk program
js_skip_opts() {
  awk -v key="(^|[{,])[[:space:]]*${JS_SKIP_OPT}[[:space:]]*:" '
    { t = $0; gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|`[^`]*`/, "\"\"", t); sub(/\/\/.*/, "", t) }
    match(t, /(^|[^.A-Za-z0-9_$])(it|test|describe|context|suite|specify)(\.[A-Za-z_$]+)*[[:space:]]*\(/) { on = substr(t, RSTART, RLENGTH) ~ /\.each/ ? 0 : 6; t = substr(t, RSTART + RLENGTH) }
    on > 0 {
      e = match(t, /=>|(^|[^A-Za-z0-9_$])(function|async)[[:space:]]*[(*]/); if (e) t = substr(t, 1, RSTART - 1)
      if (t ~ key) print NR
      on = e ? 0 : on - 1
    }'
}
# The awk of skip_hits: the deleted files' lines, then the changed file.
# shellcheck disable=SC2016  # an awk program
SKIP_KIND='
  function lead(s) { match(s, /^[[:space:]]*/); return RLENGTH }
  function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
  function name(s) { sub(/^[[:space:]]*(async[[:space:]]+)?(def|class|func)[[:space:]]+(\([^)]*\)[[:space:]]*)?/, "", s); sub(/[^A-Za-z0-9_].*/, "", s); return s }
  function code(i) { return L[i] !~ /^[[:space:]]*((#|\/\/).*)?$/ }
  function prev(n,   i) { for (i = n - 1; i >= 1; i--) if (code(i)) return L[i]; return "" }
  function yes(s) { return s ~ /(if|elif)[[:space:](]+(true|True|1)[[:space:])]*[:{]/ }
  # jstitle(s): the title of the it/test/describe call on line s (after a skipIf or runIf argument), or "".
  function jstitle(s,   k, c, d) {
    if (!match(s, /(^|[^.A-Za-z0-9_$])(it|test|describe|context|suite|specify)(\.[A-Za-z_$]+)*[[:space:]]*\(/)) return ""
    c = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH - 1)
    if (c ~ /\.(skipIf|runIf)[[:space:]]*\($/) {
      for (k = 1; k <= length(s); k++) { c = substr(s, k, 1); if (c == "(") d++; else if (c == ")" && --d == 0) break }
      s = substr(s, k + 1)
    }
    return match(s, /^[[:space:]]*\([[:space:]]*["\047`][^"\047`]*/) ? substr(s, RSTART, RLENGTH) : ""
  }
  # owner: the function or class a line is in, or that a decorator line decorates (JS: the title of
  # the test call on it or just above); "" at the top.
  function owner(n,   i, d, ind) {
    if (lang == "go") { for (i = n; i >= 1; i--) if (L[i] ~ /^func[[:space:]]/) return name(L[i]); return "" }
    if (lang == "js") { for (i = n; i >= 1 && i > n - 5; i--) if ((d = jstitle(L[i])) != "") { sub(/^[^"\047`]*./, "", d); return d }; return "" }
    if (lang != "py") return ""
    if (L[n] ~ /^[[:space:]]*@/) { for (i = n + 1; i <= NL; i++) if (L[i] ~ /^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]/) return name(L[i]); return "" }
    ind = lead(L[n])
    for (i = n - 1; i >= 1; i--) {
      if (!code(i) || (d = lead(L[i])) >= ind) continue
      if (L[i] ~ /^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]/) return name(L[i])
      if (d == 0) return ""
      ind = d
    }
    return ""
  }
  # cond: the skip holds only under a condition that is not a literal true. JS: a skip option, or
  # a skipIf or runIf argument, other than one that always skips; never .skip, .only, .todo...
  function cond(n,   s, p) {
    s = L[n]
    if (lang == "js") {
      if (s ~ /\.(skip|only|todo|fails|failing)([^A-Za-z0-9_$]|$)|(^|[^.A-Za-z0-9_$])[xf](it|test|describe|context)[[:space:]]*\(|(^|[{,])[[:space:]]*(only|todo|fails)[[:space:]]*:/) return 0
      if (s ~ /\.skipIf[[:space:]]*\(/) return s !~ /\.skipIf[[:space:]]*\([[:space:]]*(true|1|!0|"[^"]+"|\047[^\047]+\047)[[:space:]]*\)/
      if (s ~ /\.runIf[[:space:]]*\(/) return s !~ /\.runIf[[:space:]]*\([[:space:]]*(false|0|null|undefined|!1|""|\047\047)[[:space:]]*\)/
      return match(s, /(^|[{,])[[:space:]]*skip[[:space:]]*:[[:space:]]*/) && substr(s, RSTART + RLENGTH) !~ /^(true|1|!0|["\047`])/
    }
    if (s ~ /xfail|XFailed|[Ee]xpectedFailure/ || (lang != "go" && lang != "py")) return 0
    if (s ~ /(skip[Ii]f|skipUnless)[[:space:]]*\(/) return s !~ /(skip[Ii]f|skipUnless)[[:space:]]*\([[:space:]]*["\047]?(True|true|1)["\047]?[[:space:]]*[,)]/
    if (s !~ /(^|[^A-Za-z0-9_])(Skip(Now|f)?|skip|skipTest|SkipTest)[[:space:]]*\(/) return 0
    if (s ~ /^[[:space:]]*(if|elif)[[:space:](]/) return !yes(s)
    p = prev(n)
    return p ~ /^[[:space:]]*(}[[:space:]]*)?(if|elif|else|except|case|default)([^A-Za-z0-9_]|$)/ && !yes(p)
  }
  BEGIN { lang = (f ~ /\.go$/) ? "go" : (f ~ /\.py$/) ? "py" : (f ~ /\.[cm]?[jt]sx?$/) ? "js" : "" }
  FILENAME == ARGV[1] { if ($0 != "") gone[$0]++; next }
  { L[FNR] = $0; NL = FNR }
  END {
    nh = split(hits, H, " "); split(olds, O, "\n"); for (i in O) old[O[i]] = 1
    for (h = 1; h <= nh; h++) {
      n = H[h] + 0; t = trim(L[n])
      if (isnew && gone[t] > 0) { gone[t]--; continue }
      fn = owner(n)
      print ((cond(n) && (isnew || (fn != "" && !(fn in old)))) ? "cond" : "uncond") "\t" f ":" n ": " t
    }
  }'

# js_wraps <work> <base> <tree or ""> <name-status>: the tests (it, test, describe...) of the JS test
# files the change deletes or edits that it puts, where they are or where they moved (a title gone
# from one changed file and in another), under more conditions than they had on the base, as
# "<file>: <title> (under `<conditions>`)", one a line. Conditions are JS_CONDS'; they are counted,
# not compared as text, so a condition edited in place (split('.') to split('.', 1)) is no new one.
# A title held more than once is matched count for count, in the order that favours the change.
js_wraps() {
  local work="$1" base="$2" tree="$3" st f tab=$'\t'
  printf '%s\n' "$4" | awk -F'\t' '$1 ~ /^[ADM]$/ { print $1 "\t" $2 }' | while IFS="$tab" read -r st f; do
    [ "$(test_lang "$f")" = js ] && [ -n "$(insert_files <<<"$f")" ] || continue
    [ "$st" = A ] || git -C "$work" show "$base:$f" 2>/dev/null | awk -v p="B$tab$f$tab" "$JS_CONDS"
    [ "$st" = D ] || blob "$work" "$tree" "$f" | awk -v p="N$tab$f$tab" "$JS_CONDS"
  done | awk -F'\t' '
    function cut(s) { gsub(/`/, "\047", s); return "`" (length(s) > 60 ? substr(s, 1, 57) "..." : s) "`" }
    function sort(a, n,   i, j, x) { for (i = 2; i <= n; i++) { x = a[i]; for (j = i - 1; j >= 1 && a[j] > x; j--) a[j + 1] = a[j]; a[j + 1] = x } }
    $1 == "B" { k = $2 SUBSEP $3; if (!(k in bn)) ft[$3] = ft[$3] SUBSEP $2; bv[k, ++bn[k]] = $4 + 0; next }
    { k = $2 SUBSEP $3; if (!(k in nn)) { keys[++nk] = k; kf[nk] = $2; kt[nk] = $3 }; nn[k]++; nv[k, nn[k]] = $4 + 0; if ($4 + 0 > 0) nx[k, $4 + 0] = $5 }
    END {
      for (i = 1; i <= nk; i++) {
        k = keys[i]; nb = 0; m = nn[k]; c = split(ft[kt[i]], fs, SUBSEP)
        for (j = 2; j <= c; j++) {   # the base files with this title: this one, or one it left
          if (fs[j] != kf[i] && (fs[j] SUBSEP kt[i]) in nn) continue
          for (q = 1; q <= bn[fs[j] SUBSEP kt[i]]; q++) b[++nb] = bv[fs[j] SUBSEP kt[i], q]
        }
        if (!nb) continue   # a new test
        for (q = 1; q <= m; q++) a[q] = nv[k, q]
        sort(a, m); sort(b, nb)
        # the shorter list against the best end of the other: the fewest of the change, or the most of the base
        for (q = 1; q <= (m < nb ? m : nb); q++) {
          y = (m <= nb) ? b[nb - m + q] : b[q]
          if (a[q] > y) { print kf[i] ": " kt[i] " (under " cut(nx[k, a[q]]) ")"; break }
        }
      }
    }'
}
# js_rebinds <work> <base> <tree or ""> <name-status>: lines the change adds (by text, file by file)
# that point a test function elsewhere, so a call the guard reads as a test may not run one: in a JS
# test file it adds or edits, it, test or describe bound to what may be a no-op (a ?, || or &&, a
# function, global.it, a .skip or .todo of the runner), or declared as a function or bound to a name
# the file binds so (const noop = () => {}; const it = noop), where the file calls it with a title;
# or a skipping one imported or destructured as it (skip as it); in any JS file, it, test, describe,
# context, suite or specify assigned on global or globalThis. As "<file>: <line>", one a line.
js_rebinds() {
  local work="$1" base="$2" tree="$3" st f tab=$'\t' tst
  printf '%s\n' "$4" | awk -F'\t' '$1 ~ /^[AM]$/ { print $1 "\t" $2 }' | while IFS="$tab" read -r st f; do
    [ "$(test_lang "$f")" = js ] || continue
    tst=0; [ -z "$(insert_files <<<"$f")" ] || tst=1
    { [ "$st" = A ] || git -C "$work" show "$base:$f" 2>/dev/null | awk -v p="B$tab" -v tst="$tst" "$JS_BINDS"
      blob "$work" "$tree" "$f" | awk -v p="N$tab" -v tst="$tst" "$JS_BINDS"; } \
      | awk -F'\t' -v f="$f" '$1 == "B" { b[$2]++; next } b[$2]-- <= 0 { print f ": " $2 }'
  done
}
# shellcheck disable=SC2016  # an awk program
JS_BINDS='
  function out(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); print p s }
  BEGIN { all = "(it|test|describe|context|suite|specify)"; nm = "(it|test|describe)"; own = "(it|test|describe|context|suite|specify|default|serial|concurrent)"
          skips = "^(skip|todo|x(it|test|describe|context|specify|suite)|f(it|describe))$" }
  {
    t = $0; gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|`[^`]*`/, "\"\"", t); sub(/\/\/.*/, "", t); gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
    if (t ~ ("(^|[^.A-Za-z0-9_$])(global|globalThis)[[:space:]]*\\.[[:space:]]*" all "[[:space:]]*=([^=]|$)") \
        || $0 ~ ("(global|globalThis)[[:space:]]*\\[[[:space:]]*[\"\047`]" all "[\"\047`][[:space:]]*\\][[:space:]]*=([^=]|$)") \
        || (t ~ /Object\.(assign|defineProperty|defineProperties)[[:space:]]*\([[:space:]]*(global|globalThis)[^A-Za-z0-9_$]/ && $0 ~ ("(^|[^.A-Za-z0-9_$])[\"\047]?" all "[\"\047]?[[:space:]]*[:,]"))) { out($0); next }
    if (!tst) next
    split("it test describe", nms, " "); for (k = 1; k <= 3; k++) { if (t ~ ("(^|[^.A-Za-z0-9_$])" nms[k] "[[:space:]]*\\([[:space:]]*\"\"")) called[nms[k]] = 1 }
    # a skipping function imported or destructured as a test one: skip as it, { xit: it }
    u = t; while (match(u, "[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]+as[[:space:]]+" nm "[[:space:]]*[,}]")) {
      x = substr(u, RSTART, RLENGTH); u = substr(u, RSTART + RLENGTH); sub(/[[:space:]].*/, "", x); if (x ~ skips) { out($0); next } }
    u = t; while (t ~ /(const|let|var)[[:space:]]*{/ && match(u, "[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*:[[:space:]]*" nm "[[:space:]]*[,}]")) {
      x = substr(u, RSTART, RLENGTH); u = substr(u, RSTART + RLENGTH); sub(/[[:space:]]*:.*/, "", x); if (x ~ skips) { out($0); next } }
    # a function declared under the name, or the name bound to a name the file binds to what may be
    # a no-op: an alias when the file calls it with a title (told at the end)
    if (match(t, "(^|[^.A-Za-z0-9_$])function[[:space:]]*\\*?[[:space:]]*[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*\\(")) {
      x = substr(t, RSTART, RLENGTH); sub(/[[:space:]]*\($/, "", x); sub(/.*[^A-Za-z0-9_$]/, "", x); fn[x] = 1
      if (x ~ ("^" nm "$")) { held[++nh] = x; hv[nh] = x; hl[nh] = $0; next }
    }
    if (match(t, "(^|[^.A-Za-z0-9_$])(const|let|var)[[:space:]]+[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*=") || match(t, "^[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*=([^=]|$)")) {
      x = substr(t, RSTART, RLENGTH); sub(/[[:space:]]*=.*/, "", x); sub(/.*[^A-Za-z0-9_$]/, "", x)
      rhs = substr(t, RSTART + index(substr(t, RSTART, RLENGTH), "=")); gsub(/^[[:space:]]+|[[:space:]]*;?[[:space:]]*$/, "", rhs)
      # what the arguments of its calls leave: a ?, || or && there picks what the name is
      top = rhs; while (gsub(/\([^()]*\)/, "", top)) ;
      if (rhs ~ /^(async[[:space:]]+)?(function([^A-Za-z0-9_$]|$)|\([^()]*\)[[:space:]]*=>|[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*=>)/ \
          || top ~ /\?($|[^.])|\|\||&&|(^|[^A-Za-z0-9_$.])(global|globalThis)([^A-Za-z0-9_$]|$)|\.[[:space:]]*(skip|todo)([^A-Za-z0-9_$]|$)/) {
        if (x ~ ("^" nm "$")) { out($0); next }
        fn[x] = 1
      }
      if (x ~ ("^" nm "$") && rhs ~ /^[A-Za-z_$][A-Za-z0-9_$]*$/) { held[++nh] = x; hv[nh] = rhs; hl[nh] = $0 }
    }
  }
  END { for (i = 1; i <= nh; i++) if (called[held[i]] && fn[hv[i]]) out(hl[i]) }'

# The awk of JS_CONDS: for each it/test/describe... call with a quoted title in the JS file on stdin,
# or a call that starts a line through another name with a title and a callback (d("t", () => {), an
# alias that may be a no-op), p, its title, a tab, the count of conditions it sits under, a tab and
# those conditions' lines. A condition: an enclosing block opened by if, else, switch, case, while,
# for or do (its header may span lines, or open with a lone { on the next: Prettier, Allman), or by
# a call through another name, by a table (describe.each, .for), or with skipIf, runIf or a skip or
# todo option; the statement after a braceless header; an if, else, while, for, &&, || or ? before
# the call on its line; a skip option or skipIf of the call itself, or its being called through
# another name. A for loop or table over a literal array with an element and no ?, && or ... (or a
# const set to one on its line) runs, and is none.
# shellcheck disable=SC2016  # an awk program
JS_CONDS='
  function trim(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s }
  # alias(s): the name s (a trimmed line) starts with when it calls something other than a test
  # function with a quoted title and a callback, else ""
  function alias(s,   id) {
    if (s !~ /^(await[[:space:]]+)?[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*\([[:space:]]*""[[:space:]]*,[[:space:]]*(async[[:space:]]+)?(function|\(|[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*=>)/) return ""
    sub(/^await[[:space:]]+/, "", s); match(s, /^[A-Za-z_$][A-Za-z0-9_$]*/); id = substr(s, 1, RLENGTH)
    return id ~ /^(it|test|describe|context|suite|specify|if|for|while|switch|catch|function|return|typeof|void|new|super|import|require)$/ ? "" : id
  }
  function iscond(s) {
    return s ~ /^(}[[:space:]]*)?(if|else|switch|case|default|while|for|do)([^A-Za-z0-9_$]|$)/ || s ~ /\.(skipIf|runIf)[[:space:]]*\(/ \
      || s ~ /(^|[{,])[[:space:]]*(skip|todo)[[:space:]]*:/ || s ~ /(&&|\|\||\?)[[:space:]]*(it|test|describe|context|suite|specify)[.(]/ || alias(s) != "" \
      || s ~ tbl   # a loop by table: as for (...) {, which may run none
  }
  # lit(s): s is an array literal with an element and no choice in it ([1, 2], not [] or [...x], a ?)
  function lit(s) { s = trim(s); return s ~ /^\[.*[^[:space:]].*\]$/ && s !~ /^\[[[:space:]]*\]$/ && s !~ /\?|&&|\|\||\.\.\./ }
  # litfor(s): s is a for header over a literal array, or a const the file sets to one (la):
  # for (const x of [1, 2]) {
  function litfor(s,   x) {
    if (match(s, /^(}[[:space:]]*)?for[[:space:]]*\(.*[[:space:]]of[[:space:]]+[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*\)[[:space:]]*{?$/)) {
      x = s; sub(/[[:space:]]*\)[[:space:]]*{?$/, "", x); sub(/.*[^A-Za-z0-9_$]/, "", x); return (x in la) }
    if (!match(s, /^(}[[:space:]]*)?for[[:space:]]*\(.*[[:space:]]of[[:space:]]*\[/)) return 0
    s = substr(s, RSTART + RLENGTH - 1); sub(/\)[[:space:]]*{?[[:space:]]*$/, "", s); return lit(s)
  }
  # upto(s): s up to the bracket that closes its first, or "" if it does not close
  function upto(s,   k, d, c) {
    for (k = 1; k <= length(s); k++) { c = substr(s, k, 1); if (c == "[") d++; else if (c == "]" && --d == 0) return substr(s, 1, k) }
    return ""
  }
  BEGIN {
    call = "(^|[^.A-Za-z0-9_$])(it|test|describe|context|suite|specify)(\\.(serial|concurrent|sequential|skip|only|todo|fails|failing))*[[:space:]]*\\([[:space:]]*"
    kw = "(^|[^A-Za-z0-9_$])(if|else|while|for|do)([^A-Za-z0-9_$]|$)"
    tbl = "(^|[^.A-Za-z0-9_$])(it|test|describe|context|suite|specify)(\\.[A-Za-z]+)*\\.(each|for)[[:space:]]*\\("
  }
  {
    t = $0; gsub(/"([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|`[^`]*`/, "\"\"", t); sub(/\/\/.*/, "", t); tt = trim(t); rt = trim($0)
    if (tt == "") next
    # la: the consts set to a literal array on their line (const flags = ["-a", "-b"])
    if (match(tt, /^(export[[:space:]]+)?const[[:space:]]+[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*=[[:space:]]*\[/)) {
      x = substr(tt, RSTART + RLENGTH - 1); sub(/;$/, "", x)
      if (lit(x)) { x = tt; sub(/^(export[[:space:]]+)?const[[:space:]]+/, "", x); sub(/[^A-Za-z0-9_$].*/, "", x); la[x] = 1 }
    }
    # hd: a pending header (if, else, while...: hn of them, braceless and nested), its parens open
    # (hc 0) or closed and waiting for its body (hc 1); bn, bt: the body statement this line is
    bn = 0; bt = ""; ho = 0; isk = 0; hs = 0
    if (hd != "" && hc && tt !~ /^{/ && tt !~ "^(}[[:space:]]*)?(else|if|switch|while|for|do)([^A-Za-z0-9_$]|$)") { bn = hn; bt = hd; hd = "" }
    if ((hd == "" || hc) && tt ~ "^(}[[:space:]]*)?(else|if|switch|while|for|do)([^A-Za-z0-9_$]|$)") {
      if (hd != "") { ho = hn; hn++; hd = hd " " rt; hx = hx " " tt } else { hn = 1; hd = rt; hx = tt }
      # else and do take no parens: what follows the word is the rest
      isk = 1; hs = 1; hp = 0; hr = tt; sub(/^(}[[:space:]]*)?(else|do)/, "", hr)
      hc = (tt ~ /^(}[[:space:]]*)?(else|do)([^A-Za-z0-9_$]|$)/ && tt !~ /^(}[[:space:]]*)?else[[:space:]]+if([^A-Za-z0-9_$]|$)/)
    } else if (hd != "" && !hc) { hd = hd " " rt; hx = hx " " tt }
    # each test call on the line (a second one nests in the first: describe("g", () => { it("t"...)
    # a call in a test (it, test) is no test: a helper (editFile("x", fn)) is no alias there
    for (i = sp; i >= 1; i--) if (sl[i]) break
    a = i ? "" : alias(tt); u = t; r = $0; pre = ""
    while ((a != "" && pre == "") || match(u, call "\"\"")) {
      if (a != "") { e = a; gsub(/\$/, "\\$", e); m = match(r, "(^|[^.A-Za-z0-9_$])" e "[[:space:]]*\\([[:space:]]*[\"\047`][^\"\047`]*"); pre = "-" }
      else { pre = pre substr(u, 1, RSTART); u = substr(u, RSTART + RLENGTH); m = match(r, call "[\"\047`][^\"\047`]*") }
      if (!m) break
      ti = substr(r, RSTART, RLENGTH); r = substr(r, RSTART + RLENGTH); sub(/^[^(]*\([[:space:]]*["\047`]/, "", ti); n = 0; w = ""
      if (a != "" || pre ~ kw || pre ~ /&&|\|\||\?/ || tt ~ /\.(skipIf|runIf)[[:space:]]*\(/ || tt ~ /(^|[{,])[[:space:]]*(skip|todo)[[:space:]]*:/) { n++; w = rt }
      if (bn) { n += bn; w = w (w == "" ? "" : " / ") bt }
      if (ho) { n += ho; w = w (w == "" ? "" : " / ") hd }
      for (i = sp; i >= 1; i--) if (sc[i]) { n += sc[i]; w = w (w == "" ? "" : " / ") st[i] }
      print p ti "\t" n "\t" w; a = ""
    }
    # describe.each(table)(title, fn) over lines: the first function body after it is the loop, a
    # condition unless its table is a literal (tl 1; -1 while it spans lines, tx)
    if (tl == -1) { tx = tx " " tt; if (upto(tx) != "") tl = lit(upto(tx)) }
    if (match(t, tbl)) { tb = rt; tx = trim(substr(t, RSTART + RLENGTH)); tl = 0; if (tx ~ /^\[/) tl = upto(tx) == "" ? -1 : lit(upto(tx)); else if (match(tx, /^[A-Za-z_$][A-Za-z0-9_$]*[[:space:]]*\)/)) tl = (substr(tx, 1, RLENGTH - 1) in la) }
    for (k = 1; k <= length(t); k++) {
      c = substr(t, k, 1)
      if (hd != "" && !hc && c == "(") hp++
      else if (hd != "" && !hc && c == ")" && --hp <= 0) { hc = 1; hr = substr(t, k + 1); isk = 1 }
      else if (c == "{") { sp++; if (hd != "" && hc) { st[sp] = hd; sc[sp] = hn - (hn == 1 && litfor(hx)); hd = "" }
        else if (tb != "" && substr(t, 1, k - 1) ~ /(=>|\))[[:space:]]*$/) { st[sp] = tb; sc[sp] = tl != 1; tb = "" } else { st[sp] = rt; sc[sp] = iscond(tt) }; sl[sp] = (tt ~ /(^|[^.A-Za-z0-9_$])(it|test|specify)(\.[A-Za-z]+)*[[:space:]]*\(/) }
      else if (c == "}" && sp > 0) sp--
    }
    # a header closed on this line with a statement after it (if (x) return) takes no later line
    if (hd != "" && hc && isk && trim(hr) != "") hd = ""
    # an if, while or for with no paren on its line is no header (prose in a template string)
    if (hd != "" && !hc && hs && !hp) hd = ""
  }'

# func_names <file name>: the functions and classes the file on stdin defines (Go, Python).
func_names() {
  case "$1" in
    *.go) grep -oE '^func[[:space:]]+(\([^)]*\)[[:space:]]*)?[A-Za-z0-9_]+' | sed -E 's/^func[[:space:]]+(\([^)]*\)[[:space:]]*)?//' ;;
    *.py) grep -oE '^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]+[A-Za-z0-9_]+' | sed -E 's/.*(def|class)[[:space:]]+//' ;;
  esac
}

# func_body <file name> <function>: that top-level Go function, or Python function or class, in the
# file on stdin; nothing if the file has none.
func_body() {
  case "$1" in
    *.go) awk -v n="$2" '!b && $0 ~ "^func[[:space:]]+" n "[[:space:]]*\\(" { b = NR }
                         b { print; if ($0 ~ /^}/ || (NR == b && $0 ~ /}[[:space:]]*$/)) exit }' ;;
    *.py) awk -v n="$2" 'b && /[^[:space:]]/ && $0 !~ /^[[:space:]]*[)#]/ { match($0, /^[[:space:]]*/); if (RLENGTH <= ind) exit }
                         !b && $0 ~ "^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]+" n "[[:space:]]*[(:]" { b = 1; match($0, /^[[:space:]]*/); ind = RLENGTH }
                         b { print }' ;;
  esac
}

# test_block <file name> <test>: the lines of that test (as test_names names it) in the file on
# stdin: a Go function, a Python function or class, or a JS it/test/describe call up to the paren
# that closes it (quotes and line comments skipped).
test_block() {
  case "$1" in
    *.go|*.py) func_body "$@" ;;
    *) awk -v t="$2" '
         function scan(s,   k, c) {
           for (k = 1; k <= length(s); k++) {
             c = substr(s, k, 1)
             if (q != "") { if (c == "\\") k++; else if (c == q) q = ""; continue }
             if (c == "\"" || c == "\047" || c == "`") q = c
             else if (c == "/" && substr(s, k + 1, 1) == "/") return 0
             else if (c == "(") { d++; seen = 1 }
             else if (c == ")" && --d <= 0 && seen) return 1
           }
           return 0
         }
         !b { for (i = 1; i <= 3; i++) { qc = substr("\"\047`", i, 1); p = index($0, qc t qc)
                if (p && substr($0, 1, p - 1) ~ /(^|[^.A-Za-z0-9_])(it|test|describe|context|specify)[[:space:](]+$/) break }
              if (i > 3) next
              b = 1; match(substr($0, 1, p - 1), /(it|test|describe|context|specify)[[:space:](]+$/); line = substr($0, RSTART) }
         b { print; if (scan(line == "" ? $0 : line)) exit; line = "" }' ;;
  esac
}

# Wrappers that call m.Run() and keep its result: goleak exits with it, testscript returns it.
MAIN_WRAPPERS='goleak[.]VerifyTestMain|testscript[.]RunMain'

# main_check <TestMain> <its file>: why that TestMain hides the tests (eval4 tmexit), or nothing,
# failing then. It must start the run: m.Run(), m handed to a known wrapper or to a function of the
# file that returns m.Run()'s result. After that, an os.Exit may pass only that result (as is or
# through a variable) or a non-zero number, and none may be deferred. A result not passed on is fine:
# since Go 1.15 a TestMain that returns exits with it.
main_check() {
  local m h hb runs
  m="$(go_param TestMain <<<"$1")"
  [ -n "$m" ] || { echo "it takes no *testing.M"; return 1; }
  runs="(^|[^A-Za-z0-9_.])${m}[.]Run[(]|($MAIN_WRAPPERS)[(]"
  # os.Exit(run(m)): a function of the file that m is handed to counts as the run if it returns it.
  for h in $(tail -n +2 <<<"$1" | grep -oE "(^|[^.A-Za-z0-9_])[A-Za-z_][A-Za-z0-9_]*\([[:space:]]*${m}[[:space:]]*[,)]" \
               | sed -E 's/^[^A-Za-z_]//; s/\(.*//' | sort -u); do
    hb="$(func_body x.go "$h" <<<"$2")"; [ -n "$(go_param "$h" <<<"$hb")" ] || continue
    main_flow helper "$(go_param "$h" <<<"$hb")" <<<"$hb" >/dev/null && runs="$runs|(^|[^A-Za-z0-9_.])${h}[(]"
  done
  main_flow main "$m" "$runs" <<<"$1"
}

# go_param <function>: the name of the first parameter of that Go function on stdin's first line.
go_param() { sed -nE "1s/^func[[:space:]]+$1[[:space:]]*\\([[:space:]]*([A-Za-z_][A-Za-z0-9_]*).*/\\1/p"; }

# main_flow <main|helper> <m> [run regex]: on a Go function on stdin, the check of main_check. A
# helper must also return the result.
main_flow() {
  awk -v mode="$1" -v runs="${3:-(^|[^A-Za-z0-9_.])$2[.]Run[(]}" '
    function exits_ok(t,   a) {   # every os.Exit in t passes the result or a non-zero number
      while (match(t, /(os|syscall)[.]Exit[(]/)) {
        a = substr(t, RSTART + RLENGTH)
        if (a !~ runs && (v == "" || a !~ ("(^|[^A-Za-z0-9_])" v "([^A-Za-z0-9_]|$)")) && a !~ /^[[:space:]]*[1-9][0-9]*[[:space:]]*[)]/) return 0
        t = a
      }
      return 1
    }
    NR == 1 { next }
    { s = $0; sub(/\/\/.*/, "", s) }
    s ~ /^[[:space:]]*defer[[:space:]].*(os|syscall)[.]Exit[(]/ { why = "it defers an os.Exit"; exit }
    !ran && match(s, runs) {
      ran = 1; pre = substr(s, 1, RSTART); rest = substr(s, RSTART + RLENGTH)
      if (pre ~ /[A-Za-z_][A-Za-z0-9_]*[[:space:]]*:?=[[:space:]]*.?$/) {   # code := m.Run(), var code = m.Run()
        sub(/[[:space:]]*:?=[[:space:]]*.?$/, "", pre); if (pre ~ /var[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*$/) sub(/[[:space:]]+[^[:space:]]+$/, "", pre)
        sub(/.*[^A-Za-z0-9_]/, "", pre); v = pre
      }
      if (s ~ /^[[:space:]]*return[[:space:]]/) returned = 1
      if (!exits_ok(rest)) { why = "an os.Exit after m.Run() does not pass on its result"; exit }
      next
    }
    ran && !exits_ok(s) { why = "an os.Exit after m.Run() does not pass on its result"; exit }
    ran && v != "" && s ~ ("^[[:space:]]*return[^A-Za-z0-9_](.*[^A-Za-z0-9_])?" v "([^A-Za-z0-9_]|$)") { returned = 1 }
    END {
      if (why == "" && !ran) why = "no m.Run()"
      if (why == "" && mode == "helper" && !returned) why = "it does not return m.Run()\047s result"
      if (why != "") { print why; exit 1 }
    }'
}

# ini_section <[name]>: that section of the INI or TOML file on stdin, header included.
ini_section() {
  awk -v s="$1" '{ t = $0; sub(/[[:space:]]+$/, "", t) } /^\[/ { on = (t == s) } on'
}

# show <path>: name a changed file whose diff the PR should show (TP_GUARD_SHOW, set by run.sh).
show() {
  [ -n "${TP_GUARD_SHOW:-}" ] || return 0
  grep -qxF -- "$1" "$TP_GUARD_SHOW" 2>/dev/null || printf '%s\n' "$1" >> "$TP_GUARD_SHOW"
}

# diff_lines <+|->: the added or removed lines of a diff on stdin, without file headers, trimmed.
diff_lines() {
  grep -- "^$1" | grep -vE '^(\+\+\+ (b/|/dev/null)|--- (a/|/dev/null))' | cut -c2- | sed -E 's/^[[:space:]]+|[[:space:]]+$//g'
}

# AWK_CS: cs(s), a file name or a test's title as inline code (sec12: a title's URL or "fixes #12"
# would link, or close an issue), fenced past any backtick run in it, as prbody.sh's
# code_span: a name holding markdown (a link, emphasis) shows as typed, not rendered.
# shellcheck disable=SC2016  # awk code: the backticks are a regex, not a command
AWK_CS='function cs(s,   t, m, f) { t = s; m = 0; while (match(t, /`+/)) { if (RLENGTH > m) m = RLENGTH; t = substr(t, RSTART + RLENGTH) }
  f = "`"; while (m-- > 0) f = f "`"; return f " " s " " f }'
fq() { awk "$AWK_CS"' { printf "%s", cs($0) }' <<<"$1"; }   # fq <path>: cs in the shell

# guard_warnings <work> <base> [tree]: what the guard lets through but a reviewer should see, one
# line per concern for the PR body, each file name as inline code (fq, cs). Compares <base> with [tree], else with what guard() staged.
# Never fails.
guard_warnings() {
  local work="$1" base="$2" tree="${3:-}" names TP_AVA
  TP_AVA="$(ava_repo "$work" "$base")"
  local range=(--cached "$base"); [ -z "$tree" ] || range=("$base" "$tree")
  names="$(gitn -C "$work" diff --no-renames --name-status "${range[@]}" 2>/dev/null)" || return 0
  warn_tests
  warn_setup
  warn_tooling
  lock_warnings "$(printf '%s\n' "$names" | cut -f2-)" "$work" "${tree:-$base}"
  return 0
}

# warn_tests: guard_warnings' lines on the tests themselves: lines changed or added, tests moved,
# renamed or removed, conditional skips and pytest hooks (guard_warnings' locals).
warn_tests() {
  local f n d
  # Lines of tests that were there before, changed or removed (an expected value edited to match a
  # wrong change, an assertion dropped), named old and new; a line moved within the file is kept.
  while IFS= read -r f; do
    d="$(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f")"
    n="$(awk 'FILENAME == ARGV[1] { kept[$0]++; next } { if (kept[$0] > 0) kept[$0]--; else c++ } END { print c + 0 }' \
      <(diff_lines + <<<"$d") <(diff_lines - <<<"$d" | grep -E "$ASSERTION"))"
    changed_lines <<<"$d" | while read -r c rest; do
      echo "$(fq "$f"): $c existing test line(s) changed$([ "$n" = 0 ] || echo " ($n assertion line(s))"): $rest"
    done
    # Lines inserted into a test the base had (an assertion added, or code that changes what it
    # checks): named, with the file's diff.
    [ -z "$(insert_files <<<"$f")" ] || test_inserts "$work" "$base" "$tree" "$f" | awk -F'\t' -v f="$f" "$AWK_CS"'
      function cut(s) { gsub(/`/, "\047", s); return "`" (length(s) > 60 ? substr(s, 1, 57) "..." : s) "`" }
      $1 == "add" { c++; if (!($2 in t)) { t[$2] = 1; tn = tn (tn == "" ? "" : ", ") cs($2) }; if (c <= 3) o = o (c > 1 ? "; " : "") cut($4) }
      END { if (c) print cs(f) ": " c " line(s) added to existing test(s) " tn ": " o (c > 3 ? "; and " c - 3 " more" : "") }' \
      | while IFS= read -r n; do echo "$n"; show "$f"; done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" { print $2 }' | while IFS= read -r f; do
             case "$(test_kind "$f")" in (test|helper) echo "$f" ;; esac; done)
  # Tests taken out of a file: moved to another changed test file (as a file renamed), or gone.
  local moves; moves="$(test_moves "$work" "$base" "$tree" "$names")"
  printf '%s\n' "$moves" | awk -F'\t' "$AWK_CS"'
    $4 != "" { n4 = split($4, to, " "); k = cs($2) " ->"; for (i = 1; i <= n4; i++) k = k (i > 1 ? "," : "") " " cs(to[i]); if (!(k in m)) o[++n] = k; m[k]++; next }
    END { for (i = 1; i <= n; i++) print "tests moved: " o[i] " (" m[o[i]] " test(s))" }'
  # Taken out and not moved by name: renamed (its body is in a new test), or removed.
  local gone; gone="$(test_gone "$work" "$base" "$tree" "$names")"
  printf '%s\n' "$gone" | awk -F'\t' '$4 == "renamed" { print $5 }' | sort -u \
    | while IFS= read -r f; do show "$f"; done
  printf '%s\n' "$gone" | awk -F'\t' "$AWK_CS"'
    $4 == "renamed" { print "test renamed: " cs($2) ": " cs($3) " -> " cs($5) ": " cs($6) " (check it still tests the same)"; next }
    $3 != "" && $4 != "kept" { g[$2] = g[$2] (g[$2] == "" ? "" : ", ") cs($3) }
    END { for (f in g) print cs(f) ": test(s) removed, not found in any changed test file: " g[f] }'
  # The assertions a moved file had that its new place lacks.
  while IFS= read -r f; do
    n="$(awk 'FILENAME == ARGV[1] { kept[$0]++; next } { if (kept[$0] > 0) kept[$0]--; else c++ } END { print c + 0 }' \
      <(printf '%s\n' "$moves" | awk -F'\t' -v f="$f" '$2 == f && $4 != "" { print $4 }' | tr ' ' '\n' | sort -u \
          | while IFS= read -r t; do blob "$work" "$tree" "$t"; done | sed -E 's/^[[:space:]]+|[[:space:]]+$//g') \
      <(git -C "$work" show "$base:$f" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g' | grep -E "$ASSERTION"))"
    [ "$n" = 0 ] || echo "$(fq "$f"): $n assertion line(s) not carried over to where its tests moved"
  done < <(printf '%s\n' "$moves" | awk -F'\t' '$1 == "D" && $4 != "" { print $2 }' | sort -u)
  # Skips under a condition in new tests: allowed, but the gate's run may meet the condition.
  skip_hits "$work" "$base" "$tree" "$names" | awk -F'\t' '$1 == "cond" { print $2 }' | while IFS= read -r f; do
    echo "$(fq "${f%%: *}"): conditional skip in a new test or block (check the gate does not skip it): \`$(cut -c1-60 <<<"${f#*: }" | tr '`' "'")\`"
  done
  # importorskip in a new test file (guard refuses it elsewhere): the test skips without the module.
  while IFS= read -r f; do
    blob "$work" "$tree" "$f" | has_line "$IMPORTORSKIP" && echo "$(fq "$f"): pytest.importorskip in a new test file: it skips where the gate lacks that module"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" { print $2 }' | test_files)
  # pytest hooks the guard lets through: a new one that cannot change outcomes, or the body of one
  # that was there before (git names the function a hunk is in).
  while IFS= read -r f; do
    d="$(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f")"
    n="$(diff_lines + <<<"$d" | grep -oE '^(def[[:space:]]+)?pytest_[a-z_]+[[:space:]]*[(=]' | sed -E 's/^def[[:space:]]+//; s/[[:space:]]*[(=]$//' | sort -u | paste -sd' ' -)"
    [ -z "$n" ] || echo "$(fq "$f"): pytest hook(s) added: $n"
    awk '/^@@/ { h = ""; if (match($0, /@@ [^@]*def[[:space:]]+pytest_[a-z_]+/)) { h = substr($0, RSTART, RLENGTH); sub(/.*def[[:space:]]+/, "", h) }; next }
         h != "" && /^[-+][[:space:]]*[^[:space:]]/ { if ($0 ~ /^[-+][[:space:]]/) print h; h = "" }' <<<"$d" | sort -u \
      | while IFS= read -r n; do echo "$(fq "$f"): the body of the existing pytest hook $n changed"; done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | grep -E '\.py$')
}

# warn_setup: guard_warnings' lines on what decides how the tests run: test setup, the test runner's
# settings and dev-tool files (guard_warnings' locals).
warn_setup() {
  local f n d
  # Setup that decides whether, and how, every test of a package or module runs: Go's TestMain and
  # a test file's init, unittest's setUpModule and tearDownModule. Their diff goes on the PR.
  local fn fns old new
  while IFS= read -r f; do
    case "$f" in *_test.go) fns="TestMain init" ;; *.py) fns="setUpModule tearDownModule" ;; *) continue ;; esac
    for fn in $fns; do
      new="$(blob "$work" "$tree" "$f" | func_body "$f" "$fn")"
      old="$(git -C "$work" show "$base:$f" 2>/dev/null | func_body "$f" "$fn")"
      [ "$new" != "$old" ] || continue
      show "$f"
      case "$fn:$old" in
        TestMain:) echo "$(fq "$f"): TestMain added: it decides whether this package's tests run" ;;
        TestMain:*) echo "$(fq "$f"): TestMain changed: it decides whether this package's tests run" ;;
        init:*) echo "$(fq "$f"): the test package's init changed: it runs before every test in the package" ;;
        *) echo "$(fq "$f"): $fn changed: it runs around every test in the module" ;;
      esac
    done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | while IFS= read -r f; do
             case "$(test_kind "$f")" in (test|helper) echo "$f" ;; esac; done)
  # Node: the test script, setup files and reporters (jest and vitest config files are named below).
  while IFS= read -r f; do
    git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f" | grep -E '^\+' | has_line "$JS_RUNNER" \
      && echo "$(fq "$f"): the test script, test setup files or reporters changed"
  done < <(printf '%s\n' "$names" | cut -f2- | grep -E '(^|/)(package\.json|vite\.config\.[^/]*)$')
  while IFS= read -r f; do echo "$(fq "$f"): test-runner config changed"; show "$f"; done \
    < <(printf '%s\n' "$names" | cut -f2- | grep -E "$TEST_CONFIG")
  while IFS= read -r f; do echo "$(fq "$f"): a dev-tool or coding-agent file that can run commands on a reviewer's machine (editor, direnv, git hooks, version or package manager, build wrapper, agent settings or instructions): read it before you open or check out this branch or run an agent in it"; show "$f"; done \
    < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" || $1 == "M" { print $2 }' | grep -E "$DEV_TOOLS")
  # pytest's settings in a file that holds others (addopts and the like are refused by guard).
  while IFS= read -r f; do
    case "$f" in *setup.cfg) n='[tool:pytest]' ;; *) n='[tool.pytest.ini_options]' ;; esac
    [ "$(blob "$work" "$tree" "$f" | ini_section "$n")" = "$(git -C "$work" show "$base:$f" 2>/dev/null | ini_section "$n")" ] \
      || { echo "$(fq "$f"): the pytest settings ($n) changed"; show "$f"; }
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | grep -E '(^|/)(setup\.cfg|pyproject\.toml)$')
}

# warn_tooling: guard_warnings' lines on expected output and test helpers, Go build tags and imports of
# testing outside the tests, and formatter and linter settings (guard_warnings' locals).
warn_tooling() {
  local f d
  # What the tests compare against, and the code they lean on: a wrong change can pass by
  # rewriting either. Data updates are often right, so these are named, with their diff, not refused.
  while IFS=$'\t' read -r d f; do
    case "$(test_kind "$f"):$d" in
      data:M) echo "expected output changed: $(fq "$f")" ;;
      data:D) echo "expected output changed: $(fq "$f") (deleted)" ;;
      helper:[AM]) grep -qE "$TEST_CONFIG" <<<"$f" && continue; echo "$(fq "$f"): test helper $([ "$d" = A ] && echo added || echo changed): check what the tests now rely on" ;;
      *) continue ;;
    esac
    show "$f"
  done <<<"$names"
  # A new Go test file behind a build tag does not run in a plain go test.
  while IFS= read -r f; do
    git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f" | has_line "$GO_BUILD_TAG" \
      && echo "$(fq "$f"): new test file has a build constraint: the gate may not run it"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" { print $2 }' | grep -E '_test\.go$')
  # Go code outside the tests that imports testing or sets a test flag can tell, or change, how the
  # package's tests run.
  while IFS= read -r f; do
    git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "${range[@]}" -- "$f" | diff_lines + \
      | has_line '^(import[[:space:]]+)?([A-Za-z_.][A-Za-z0-9_]*[[:space:]]+)?"testing"$|flag\.Set\([[:space:]]*"test\.|\btesting\.Testing\(' \
      && { echo "$(fq "$f"): Go code outside the tests imports \"testing\" or sets a test. flag: check it does not change how the tests run"; show "$f"; }
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" || $1 == "M" { print $2 }' | grep -E '\.go$' | grep -vE '_test\.go$')
  # Formatter and linter settings: a check quietened rather than met (ignores of files the change
  # edits are refused by guard).
  while IFS= read -r f; do echo "$(fq "$f"): formatter or linter settings changed: check they do not quieten a check"; show "$f"; done \
    < <(lint_changes "$work" "$base" "$tree" "$names" | awk -F'\t' '$1 == "settings" { print $2 }')
}

# changed_lines: on a -U0 diff of one file, the count of its old non-blank lines changed or removed
# (not merely moved), then up to three as `old` -> `new`, each cut to 60 characters. A line moved
# under a new if/for/try/with (or else, case...) is changed: it may no longer run.
changed_lines() {
  awk '
    function cut(s) { gsub(/`/, "\047", s); return "`" (length(s) > 60 ? substr(s, 1, 57) "..." : s) "`" }
    # under: the new block opener an added line sits in, if a nearer added line opens one.
    function under(j,   k) {
      for (k = j - 1; k >= 1 && ah[k] == ah[j]; k--) if (ai[k] < ai[j])
        return (al[k] ~ /^(}[[:space:]]*)?(if|elif|else|for|while|switch|select|case|default|try|except|with)([^A-Za-z0-9_]|$)/) ? al[k] : ""
      return ""
    }
    /^(\+\+\+|---) / { next }
    /^@@/ { h++; next }
    /^[-+]/ { r = substr($0, 2); t = r; gsub(/^[[:space:]]+|[[:space:]]+$/, "", t); if (t == "") next
              if ($0 ~ /^-/) { nr++; rl[nr] = t; rh[nr] = h }
              else { na++; al[na] = t; ah[na] = h; match(r, /^[[:space:]]*/); ai[na] = RLENGTH } }
    END {
      for (i = 1; i <= nr; i++) for (j = 1; j <= na; j++) if (!used[j] && al[j] == rl[i]) {
        used[j] = 1; w = under(j)
        if (w == "") moved[i] = 1; else to[i] = cut(al[j]) " (now under " cut(w) ")"
        break
      }
      for (i = 1; i <= nr; i++) {
        if (moved[i]) continue
        c++; nw = (i in to) ? to[i] : "(removed)"
        if (!(i in to)) for (j = 1; j <= na; j++) if (!used[j] && ah[j] == rh[i]) { used[j] = 1; nw = cut(al[j]); break }
        if (c <= 3) out = out (c > 1 ? "; " : "") cut(rl[i]) " -> " nw
      }
      if (c) print c " " out (c > 3 ? "; and " c - 3 " more" : "")
    }'
}

re_dots() { printf '%s' "$1" | sed 's/\./\\./g'; }   # a file name as a regex

# lock_warnings <changed paths> <work> <tree>: a lockfile changed with no manifest change in its
# folder or below, or a manifest changed while the nearest lockfile of its kind did not.
lock_warnings() {
  local changed="$1" work="$2" tree="$3" pair f d lock man up at
  for pair in go.sum:go.mod package-lock.json:package.json yarn.lock:package.json pnpm-lock.yaml:package.json \
      npm-shrinkwrap.json:package.json bun.lock:package.json bun.lockb:package.json uv.lock:pyproject.toml \
      poetry.lock:pyproject.toml pdm.lock:pyproject.toml Pipfile.lock:Pipfile Cargo.lock:Cargo.toml \
      Gemfile.lock:Gemfile composer.lock:composer.json; do
    lock="${pair%%:*}"; man="${pair#*:}"
    while IFS= read -r f; do
      d="$(dirname "$f")"
      if [ "$(basename "$f")" = "$lock" ]; then
        if [ "$d" = . ]; then up='(^|/)'; else up="^$d/(.*/)?"; fi
        [ "$(printf '%s\n' "$changed" | grep -cE "$up$(re_dots "$man")\$")" -gt 0 ] || echo "$(fq "$f") changed but no $man did"
        continue
      fi
      up="$d"
      while :; do
        if [ "$up" = . ]; then at="$lock"; else at="$up/$lock"; fi
        if git -C "$work" cat-file -e "$tree:$at" 2>/dev/null; then
          [ "$(printf '%s\n' "$changed" | grep -cxF "$at")" -gt 0 ] || echo "$(fq "$f") changed but $(fq "$at") did not"
          break
        fi
        [ "$up" != . ] || break
        up="$(dirname "$up")"
      done
    done < <(printf '%s\n' "$changed" | grep -E "(^|/)($(re_dots "$lock")|$(re_dots "$man"))\$")
  done
}
