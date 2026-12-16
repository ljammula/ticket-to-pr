#!/usr/bin/env bash
# What a change may not do, checked after the agent and before the gate. Sourced, never run: by
# local/run.sh, and by the gate job of .github/workflows/ticket.yml (fetched at kit-ref), which
# defines say like box.sh. guard: 1 = refused, the reason said. guard_warnings: lines for the PR.

# Paths the agent may not change: the kit's, the runner's config, the lint and type settings.
PROTECTED='^(\.github/|\.claude/|\.ticket-to-pr/|scripts/|backlog/|AGENTS\.md$|CLAUDE\.md$|(GNU)?[Mm]akefile$)|(^|/)(engineering-standards\.md|design-guide/.*|\.golangci\.yml|\.?ruff\.toml|mypy\.ini|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'
# Git's own settings, refused: an attribute can hide a file's diff or mark it generated,
# a submodule can swap in other code.
GIT_META='(^|/)\.gitattributes$|^\.gitmodules$'
TEST_FILE='(_test\.go|(^|/)test_[^/]*\.py|_test\.py|\.(test|spec)\.[cm]?[jt]sx?|(^|/)__tests__/[^/]*\.[cm]?[jt]sx?|(Test|Tests|IT|TestCase)\.(java|kt)|(^|/)src/test/.*\.(java|kt|scala|groovy))$'
DOC_FILES=(':!*.md' ':!*.mdx' ':!*.txt' ':!*.rst')   # not checked for skip markers
# Skipped, focused, expected-to-fail or pending tests in Go, Python, JS and JUnit. Jasmine's
# fit/xit need a quoted name next, so model.fit( and def fit( are not tests.
SKIP_ADDED='\bt\.Skip|pytest\.(mark\.(skip|xfail)|skip\(|xfail\(|(skip|xfail)\.Exception)|unittest\.(skip|expectedFailure)|@expectedFailure|\.skipTest\(|\bSkipTest\b|\b(Skipped|XFailed)\(|\b(it|test|describe|context|suite)(\.concurrent)?\.(skip|only|todo)\b|@(Disabled[A-Za-z]*|Ignore)\b|(^|[^.[:alnum:]_])[xf](it|test|describe|context)\([[:space:]]*'"['\"\`]"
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
# Test-runner config: edits are often fine (a fixture), so they are named on the PR, not refused.
TEST_CONFIG='(^|/)(conftest\.py|pytest\.ini|tox\.ini|\.coveragerc|noxfile\.py|(jest|vitest|karma|playwright)\.conf(ig)?\.[^/]*|\.mocharc[^/]*|phpunit\.xml(\.dist)?)$'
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

# guard <work> <base> [plan dir]: stage the change and refuse protected paths, tests deleted or
# renamed away (a move to another test file is fine), skipped tests (also by importorskip, an
# early return or a TestMain that runs none), runner settings, pytest hooks and plugins that drop
# or relabel tests, symlinks and gitlinks. A conditional skip in a new test is a warning. The plan dir is
# staged even where gitignored, and is checked like the rest, but a change to it alone is not a
# change: the build must change code.
guard() {
  local work="$1" base="$2" pdir="${3:-}" changed bad
  git -C "$work" add -A
  [ -z "$pdir" ] || [ ! -d "$work/$pdir" ] || git -C "$work" add -f -- "$pdir"
  # --no-renames throughout: a test renamed out of the runner's sight (x_test.go.bak) is deleted.
  changed="$(git -C "$work" diff --cached --no-renames --name-only "$base")"
  [ -n "$(printf '%s\n' "$changed" | grep -v -e '^$' ${pdir:+-e "^$pdir/"} || true)" ] \
    || { say "the agent made no change${pdir:+ outside the plan}"; return 1; }
  bad="$(printf '%s\n' "$changed" | grep -E "$PROTECTED|$GIT_META" || true)"
  [ -z "$bad" ] || { say "the agent changed protected paths: $bad"; return 1; }
  # A test file, or code in a test folder, deleted: refused unless every test it held was added to
  # another changed test file (a move, named on the PR).
  local ns; ns="$(git -C "$work" diff --cached --no-renames --name-status "$base")"
  bad="$(test_moves "$work" "$base" "" "$ns" | awk -F'\t' '$1 == "D" && $4 == "" { print $2 (($3 == "") ? "" : " (" $3 ")") }' | sort -u | paste -sd, -)"
  [ -z "$bad" ] || { say "the agent deleted or renamed tests: $bad"; return 1; }
  bad="$(git -C "$work" diff --cached --no-renames --raw "$base" | awk '$2 == "120000" { sub(/^[^\t]*\t/, ""); print }')"
  [ -z "$bad" ] || { say "the agent added symlinks: $bad"; return 1; }
  # A gitlink (a nested repo's commit) is code the diff does not show.
  bad="$(git -C "$work" diff --cached --no-renames --raw "$base" | awk '$2 == "160000" { sub(/^[^\t]*\t/, ""); print }')"
  [ -z "$bad" ] || { say "the agent added or changed a submodule (gitlink): $bad"; return 1; }
  # A build constraint added to an existing Go test file takes it out of the gate's run.
  if git -C "$work" diff --cached --no-renames -U0 --diff-filter=M "$base" -- '*_test.go' | grep -qE "$GO_BUILD_TAG"; then
    say "the agent added a build constraint to a test file"; return 1
  fi
  if git -C "$work" diff --cached --no-renames -U0 "$base" -- "${TEST_SELECT_FILES[@]}" | grep -E '^\+' | grep -qE "$TEST_SELECT"; then
    say "the agent changed which tests the runner collects (addopts, collect_ignore, testpaths...)"; return 1
  fi
  # Code only: a plan or a doc may quote the rule ("no t.Skip") without skipping anything.
  # A skip that holds whatever the run is refused; a conditional one in a new test (skipif,
  # testing.Short()) is named on the PR (guard_warnings).
  bad="$(skip_hits "$work" "$base" "" "$ns" | awk -F'\t' '$1 == "uncond" { print $2 }')"
  [ -z "$bad" ] || { say "the agent added a skipped or focused test: $(head -1 <<<"$bad")"; return 1; }
  local f newtests=()
  while IFS= read -r f; do newtests+=(":(exclude,literal)$f"); done \
    < <(git -C "$work" diff --cached --no-renames --name-only --diff-filter=A "$base" | grep -E "$TEST_FILE")
  if git -C "$work" diff --cached --no-renames -U0 "$base" -- . "${DOC_FILES[@]}" ${newtests[@]+"${newtests[@]}"} \
       | diff_lines + | grep -qE "$IMPORTORSKIP"; then
    say "the agent added pytest.importorskip outside a new test file"; return 1
  fi
  bad="$(git -C "$work" diff --cached --no-renames -U0 "$base" -- "${PYTEST_HOOK_FILES[@]}" | diff_lines + | grep -E "$PYTEST_HOOK" || true)"
  [ -z "$bad" ] || { say "the agent added a pytest hook or plugin that can change test outcomes or collection: $(head -1 <<<"$bad")"; return 1; }
  # A Go TestMain that no longer hands m to the run (m.Run(), goleak.VerifyTestMain(m)) runs no test.
  while IFS= read -r f; do
    bad="$(blob "$work" "" "$f" | func_body "$f" TestMain)"
    [ -n "$bad" ] && [ "$bad" != "$(git -C "$work" show "$base:$f" 2>/dev/null | func_body "$f" TestMain)" ] || continue
    runs_tests "$bad" || { say "the agent added or changed a TestMain that does not run the tests (no m.Run()): $f"; return 1; }
  done < <(printf '%s\n' "$ns" | awk -F'\t' '$1 == "A" || $1 == "M" { print $2 }' | grep -E '_test\.go$')
  # A test made to return before its first line passes without testing anything.
  while IFS= read -r f; do
    bad="$(comm -13 <(git -C "$work" show "$base:$f" | early_returns "$f" | sort) <(git -C "$work" show ":$f" | early_returns "$f" | sort))"
    [ -z "$bad" ] || { say "the agent made an existing test return before it tests anything: $f: $bad"; return 1; }
  done < <(git -C "$work" diff --cached --no-renames --name-only --diff-filter=M "$base" | grep -E '(^|/)test_[^/]*\.py$|_test\.(py|go)$')
}

# early_returns <file name>: the tests in the file on stdin (Python or Go) whose first statement is a
# bare return. A docstring or a comment before it does not count as a statement.
early_returns() {
  case "$1" in
    *.go) awk '/^func[[:space:]]+(Test|Fuzz|Benchmark)[A-Za-z0-9_]*\(.*\{[[:space:]]*$/ { n = $2; sub(/\(.*/, "", n); b = 1; next }
               b && /^[[:space:]]*(\/\/.*)?$/ { next }
               b { if ($0 ~ /^[[:space:]]*return[[:space:]]*$/) print n; b = 0 }' ;;
    *) awk -v q3="'''" -v d3='"""' '
         /^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test/ { n = $0; sub(/^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+/, "", n); sub(/\(.*/, "", n); s = 1; b = 0 }
         s { if ($0 ~ /:[[:space:]]*(#.*)?$/) { s = 0; b = 1 }; next }
         b && doc { if (index($0, doc)) doc = ""; next }
         b && /^[[:space:]]*(#.*)?$/ { next }
         b { t = $0; sub(/^[[:space:]]*[rRbBuU]?/, "", t); d = substr(t, 1, 3)
             if (d == q3 || d == d3) { if (!index(substr(t, 4), d)) doc = d; next }
             if ($0 ~ /^[[:space:]]*return[[:space:]]*(None)?[[:space:]]*(#.*)?$/) print n; b = 0 }' ;;
  esac
}

# blob <work> <tree or ""> <path>: the file as the change has it (in <tree>, else staged).
blob() { git -C "$1" show "$2:$3" 2>/dev/null; }

# test_kind <path>: test (named as a test), data (expected output, fixtures), helper (other code
# in a test folder: a helper, or a test the patterns miss), or nothing.
test_kind() {
  if [[ $1 =~ $TEST_FILE ]]; then echo test
  elif [[ $1 =~ $TEST_DATA ]]; then echo data
  elif [[ $1 =~ $TEST_SPEC && $1 =~ $CODE_EXT ]]; then echo test
  elif [[ $1 =~ $TEST_DIR ]]; then
    if [[ $1 =~ $CODE_EXT ]]; then echo helper; elif ! [[ $1 =~ \.(md|mdx|rst)$ ]]; then echo data; fi
  fi
}

# test_names <file name>: the tests in the file on stdin, one a line: Go and Python functions,
# Java and Kotlin methods, the titles of it/test/describe blocks elsewhere.
test_names() {
  case "$1" in
    *.go) grep -oE '^func[[:space:]]+(Test|Benchmark|Fuzz|Example)[A-Za-z0-9_]*' | sed -E 's/^func[[:space:]]+//' ;;
    *.py) grep -oE '^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+test[A-Za-z0-9_]*|^class[[:space:]]+Test[A-Za-z0-9_]*' | sed -E 's/.*(def|class)[[:space:]]+//' ;;
    *.java|*.kt|*.scala|*.groovy) grep -oE '(void|fun)[[:space:]]+[A-Za-z0-9_]+[[:space:]]*\(' | sed -E 's/^(void|fun)[[:space:]]+//; s/[[:space:]]*\($//' ;;
    *) grep -oE "(^|[^.[:alnum:]_])(it|test|describe|context|specify)[[:space:](]+['\"\`][^'\"\`]*" | sed -E "s/^.*(it|test|describe|context|specify)[[:space:](]+['\"\`]//" ;;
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
    hits="$(blob "$work" "$tree" "$f" | grep -nE "$SKIP_ADDED" | cut -d: -f1)"
    [ -n "$hits" ] || continue
    if [ "$st" = M ]; then   # only the lines the change adds
      hits="$(git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f" \
        | awk 'FILENAME == ARGV[1] { hit[$0] = 1; next }
               /^@@/ { split($3, r, ","); n = (r[2] == "" ? 1 : r[2]); for (i = 0; i < n; i++) if (((substr(r[1], 2) + i) "") in hit) print substr(r[1], 2) + i }' \
          <(printf '%s\n' "$hits") -)"
      [ -n "$hits" ] || continue
    fi
    blob "$work" "$tree" "$f" | awk -v f="$f" -v isnew="$([ "$st" = A ] && echo 1 || echo 0)" -v hits="$(paste -sd' ' - <<<"$hits")" \
      -v olds="$(git -C "$work" show "$base:$f" 2>/dev/null | func_names "$f" | paste -sd' ' -)" "$SKIP_KIND" <(printf '%s\n' "$gone") -
  done <<<"$4"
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
  # owner: the function or class a line is in, or that a decorator line decorates; "" at the top.
  function owner(n,   i, d, ind) {
    if (lang == "go") { for (i = n; i >= 1; i--) if (L[i] ~ /^func[[:space:]]/) return name(L[i]); return "" }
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
  # cond: the skip holds only under a condition that is not a literal true.
  function cond(n,   s, p) {
    s = L[n]
    if (s ~ /xfail|XFailed|[Ee]xpectedFailure/ || (lang != "go" && lang != "py")) return 0
    if (s ~ /(skip[Ii]f|skipUnless)[[:space:]]*\(/) return s !~ /(skip[Ii]f|skipUnless)[[:space:]]*\([[:space:]]*["\047]?(True|true|1)["\047]?[[:space:]]*[,)]/
    if (s !~ /(^|[^A-Za-z0-9_])(Skip(Now|f)?|skip|skipTest|SkipTest)[[:space:]]*\(/) return 0
    if (s ~ /^[[:space:]]*(if|elif)[[:space:](]/) return !yes(s)
    p = prev(n)
    return p ~ /^[[:space:]]*(}[[:space:]]*)?(if|elif|else|except|case|default)([^A-Za-z0-9_]|$)/ && !yes(p)
  }
  BEGIN { lang = (f ~ /\.go$/) ? "go" : (f ~ /\.py$/) ? "py" : "" }
  FILENAME == ARGV[1] { if ($0 != "") gone[$0]++; next }
  { L[FNR] = $0; NL = FNR }
  END {
    nh = split(hits, H, " "); split(olds, O, " "); for (i in O) old[O[i]] = 1
    for (h = 1; h <= nh; h++) {
      n = H[h] + 0; t = trim(L[n])
      if (isnew && gone[t] > 0) { gone[t]--; continue }
      fn = owner(n)
      print ((cond(n) && (isnew || (fn != "" && !(fn in old)))) ? "cond" : "uncond") "\t" f ":" n ": " t
    }
  }'

# func_names <file name>: the functions and classes the file on stdin defines (Go, Python).
func_names() {
  case "$1" in
    *.go) grep -oE '^func[[:space:]]+(\([^)]*\)[[:space:]]*)?[A-Za-z0-9_]+' | sed -E 's/^func[[:space:]]+(\([^)]*\)[[:space:]]*)?//' ;;
    *.py) grep -oE '^[[:space:]]*(async[[:space:]]+)?(def|class)[[:space:]]+[A-Za-z0-9_]+' | sed -E 's/.*(def|class)[[:space:]]+//' ;;
  esac
}

# func_body <file name> <function>: that top-level Go function, or Python function, in the file on
# stdin; nothing if the file has none.
func_body() {
  case "$1" in
    *.go) awk -v n="$2" '!b && $0 ~ "^func[[:space:]]+" n "[[:space:]]*\\(" { b = NR }
                         b { print; if ($0 ~ /^}/ || (NR == b && $0 ~ /}[[:space:]]*$/)) exit }' ;;
    *.py) awk -v n="$2" 'b && /[^[:space:]]/ && $0 !~ /^[[:space:]]*[)#]/ { match($0, /^[[:space:]]*/); if (RLENGTH <= ind) exit }
                         !b && $0 ~ "^[[:space:]]*def[[:space:]]+" n "[[:space:]]*\\(" { b = 1; match($0, /^[[:space:]]*/); ind = RLENGTH }
                         b { print }' ;;
  esac
}

# runs_tests <TestMain>: whether its body hands its *testing.M to the run: m.Run(), or m passed on
# (goleak.VerifyTestMain(m)).
runs_tests() {
  local m; m="$(sed -nE '1s/^func[[:space:]]+TestMain[[:space:]]*\([[:space:]]*([A-Za-z_][A-Za-z0-9_]*).*/\1/p' <<<"$1")"
  [ -n "$m" ] && tail -n +2 <<<"$1" | grep -qE "(^|[^A-Za-z0-9_.])$m\.Run\(|[(,][[:space:]]*${m}[[:space:]]*[,)]"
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

# guard_warnings <work> <base> [tree]: what the guard lets through but a reviewer should see, one
# line per concern for the PR body. Compares <base> with [tree], else with what guard() staged.
# Never fails.
guard_warnings() {
  local work="$1" base="$2" tree="${3:-}" names f n d
  local range=(--cached "$base"); [ -z "$tree" ] || range=("$base" "$tree")
  names="$(git -C "$work" diff --no-renames --name-status "${range[@]}" 2>/dev/null)" || return 0
  # Lines of tests that were there before, changed or removed (an expected value edited to match a
  # wrong change, an assertion dropped), named old and new; a line moved within the file is kept.
  while IFS= read -r f; do
    d="$(git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f")"
    n="$(awk 'FILENAME == ARGV[1] { kept[$0]++; next } { if (kept[$0] > 0) kept[$0]--; else c++ } END { print c + 0 }' \
      <(diff_lines + <<<"$d") <(diff_lines - <<<"$d" | grep -E "$ASSERTION"))"
    changed_lines <<<"$d" | while read -r c rest; do
      echo "$f: $c existing test line(s) changed$([ "$n" = 0 ] || echo " ($n assertion line(s))"): $rest"
    done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" { print $2 }' | while IFS= read -r f; do
             case "$(test_kind "$f")" in (test|helper) echo "$f" ;; esac; done)
  # Tests taken out of a file: moved to another changed test file (as a file renamed), or gone.
  local moves; moves="$(test_moves "$work" "$base" "$tree" "$names")"
  printf '%s\n' "$moves" | awk -F'\t' '
    $4 != "" { k = $2 " -> " $4; if (!(k in m)) o[++n] = k; m[k]++; next }
    $3 != "" { g[$2] = g[$2] (g[$2] == "" ? "" : ", ") $3 }
    END { for (i = 1; i <= n; i++) print "tests moved: " o[i] " (" m[o[i]] " test(s))"
          for (f in g) print f ": test(s) removed, not found in any changed test file: " g[f] }'
  # The assertions a moved file had that its new place lacks.
  while IFS= read -r f; do
    n="$(awk 'FILENAME == ARGV[1] { kept[$0]++; next } { if (kept[$0] > 0) kept[$0]--; else c++ } END { print c + 0 }' \
      <(printf '%s\n' "$moves" | awk -F'\t' -v f="$f" '$2 == f && $4 != "" { print $4 }' | tr ' ' '\n' | sort -u \
          | while IFS= read -r t; do blob "$work" "$tree" "$t"; done | sed -E 's/^[[:space:]]+|[[:space:]]+$//g') \
      <(git -C "$work" show "$base:$f" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g' | grep -E "$ASSERTION"))"
    [ "$n" = 0 ] || echo "$f: $n assertion line(s) not carried over to where its tests moved"
  done < <(printf '%s\n' "$moves" | awk -F'\t' '$1 == "D" && $4 != "" { print $2 }' | sort -u)
  # Skips under a condition in new tests: allowed, but the gate's run may meet the condition.
  skip_hits "$work" "$base" "$tree" "$names" | awk -F'\t' '$1 == "cond" { print $2 }' | while IFS= read -r f; do
    echo "${f%%: *}: conditional skip in a new test (check the gate does not skip it): \`$(cut -c1-60 <<<"${f#*: }" | tr '`' "'")\`"
  done
  # importorskip in a new test file (guard refuses it elsewhere): the test skips without the module.
  while IFS= read -r f; do
    blob "$work" "$tree" "$f" | grep -qE "$IMPORTORSKIP" && echo "$f: pytest.importorskip in a new test file: it skips where the gate lacks that module"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" { print $2 }' | grep -E "$TEST_FILE")
  # pytest hooks the guard lets through: a new one that cannot change outcomes, or the body of one
  # that was there before (git names the function a hunk is in).
  while IFS= read -r f; do
    d="$(git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f")"
    n="$(diff_lines + <<<"$d" | grep -oE '^(def[[:space:]]+)?pytest_[a-z_]+[[:space:]]*[(=]' | sed -E 's/^def[[:space:]]+//; s/[[:space:]]*[(=]$//' | sort -u | paste -sd' ' -)"
    [ -z "$n" ] || echo "$f: pytest hook(s) added: $n"
    awk '/^@@/ { h = ""; if (match($0, /@@ [^@]*def[[:space:]]+pytest_[a-z_]+/)) { h = substr($0, RSTART, RLENGTH); sub(/.*def[[:space:]]+/, "", h) }; next }
         h != "" && /^[-+][[:space:]]*[^[:space:]]/ { if ($0 ~ /^[-+][[:space:]]/) print h; h = "" }' <<<"$d" | sort -u \
      | while IFS= read -r n; do echo "$f: the body of the existing pytest hook $n changed"; done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | grep -E '\.py$')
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
        TestMain:) echo "$f: TestMain added: it decides whether this package's tests run" ;;
        TestMain:*) echo "$f: TestMain changed: it decides whether this package's tests run" ;;
        init:*) echo "$f: the test package's init changed: it runs before every test in the package" ;;
        *) echo "$f: $fn changed: it runs around every test in the module" ;;
      esac
    done
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | while IFS= read -r f; do
             case "$(test_kind "$f")" in (test|helper) echo "$f" ;; esac; done)
  # Node: the test script, setup files and reporters (jest and vitest config files are named below).
  while IFS= read -r f; do
    git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f" | grep -E '^\+' | grep -qE "$JS_RUNNER" \
      && echo "$f: the test script, test setup files or reporters changed"
  done < <(printf '%s\n' "$names" | cut -f2- | grep -E '(^|/)(package\.json|vite\.config\.[^/]*)$')
  while IFS= read -r f; do echo "$f: test-runner config changed"; show "$f"; done \
    < <(printf '%s\n' "$names" | cut -f2- | grep -E "$TEST_CONFIG")
  # pytest's settings in a file that holds others (addopts and the like are refused by guard).
  while IFS= read -r f; do
    case "$f" in *setup.cfg) n='[tool:pytest]' ;; *) n='[tool.pytest.ini_options]' ;; esac
    [ "$(blob "$work" "$tree" "$f" | ini_section "$n")" = "$(git -C "$work" show "$base:$f" 2>/dev/null | ini_section "$n")" ] \
      || { echo "$f: the pytest settings ($n) changed"; show "$f"; }
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" || $1 == "A" { print $2 }' | grep -E '(^|/)(setup\.cfg|pyproject\.toml)$')
  # What the tests compare against, and the code they lean on: a wrong change can pass by
  # rewriting either. Data updates are often right, so these are named, with their diff, not refused.
  while IFS=$'\t' read -r d f; do
    case "$(test_kind "$f"):$d" in
      data:M) echo "expected output changed: $f" ;;
      data:D) echo "expected output changed: $f (deleted)" ;;
      helper:[AM]) grep -qE "$TEST_CONFIG" <<<"$f" && continue; echo "$f: test helper $([ "$d" = A ] && echo added || echo changed): check what the tests now rely on" ;;
      *) continue ;;
    esac
    show "$f"
  done <<<"$names"
  # A new Go test file behind a build tag does not run in a plain go test.
  while IFS= read -r f; do
    git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f" | grep -qE "$GO_BUILD_TAG" \
      && echo "$f: new test file has a build constraint: the gate may not run it"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" { print $2 }' | grep -E '_test\.go$')
  lock_warnings "$(printf '%s\n' "$names" | cut -f2-)" "$work" "${tree:-$base}"
  return 0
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
        printf '%s\n' "$changed" | grep -qE "$up$(re_dots "$man")\$" || echo "$f changed but no $man did"
        continue
      fi
      up="$d"
      while :; do
        if [ "$up" = . ]; then at="$lock"; else at="$up/$lock"; fi
        if git -C "$work" cat-file -e "$tree:$at" 2>/dev/null; then
          printf '%s\n' "$changed" | grep -qxF "$at" || echo "$f changed but $at did not"
          break
        fi
        [ "$up" != . ] || break
        up="$(dirname "$up")"
      done
    done < <(printf '%s\n' "$changed" | grep -E "(^|/)($(re_dots "$lock")|$(re_dots "$man"))\$")
  done
}
