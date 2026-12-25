#!/usr/bin/env bash
# Red on base: do the change's tests fail without the change? A test that passes on the base
# commit does not test what the ticket asked for (or the agent wrote a test of nothing). This is
# buildgate's "a new test must fail on base" rule, the one executed check its evals credited.
# Then the same tests run with the change (red_confirm): one that failed on the base must pass, by its name.
# Sourced by run.sh, never run.
#
#   TP_RED_ON_BASE=warn (default) | block | off
#     warn: the PR opens with a warning at the top; block: the ticket fails instead.
#     Only feature and bug tickets are judged; a chore may add tests that pass on base.
#   .ticket-to-pr/test-cmd   the command that runs given test files (default by stack, below);
#                            it gets the changed test files as arguments

RED_ON_BASE="${TP_RED_ON_BASE:-warn}"
RED_CASES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/redcases.py"

# sh_quote <text>: the text as one word of the box's shell. A name of plain characters stays as it is
# (the commands read as they always did); anything else (spaces, quotes, parentheses, brackets, $,
# backticks, ; and the like) goes in single quotes, so it cannot start another command.
sh_quote() {
  local q
  case "$1" in
    ''|*[!A-Za-z0-9_./:@%+=,-]*) q="$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; printf "'%s'" "$q" ;;
    *) printf '%s' "$1" ;;
  esac
}

# sh_path <name>: a file name as one word that no runner reads as an option: a leading dash gets ./.
sh_path() { case "$1" in -*) sh_quote "./$1" ;; *) sh_quote "$1" ;; esac; }

# sh_paths <names...>: sh_path of each, joined with spaces.
sh_paths() {
  local a out=""
  for a in "$@"; do out="$out${out:+ }$(sh_path "$a")"; done
  printf '%s' "$out"
}

# lines_run <function> <dir> <names, one per line>: the function with the names as its arguments, one
# each (a name may hold spaces or glob characters; a line break cannot be one).
lines_run() {
  local fn="$1" dir="$2" f a=(); shift 2
  while IFS= read -r f; do [ -z "$f" ] || a+=("$f"); done <<<"$1"
  "$fn" "$dir" ${a[@]+"${a[@]}"}
}

# changed_tests <work> <base> <tree>: test files the change adds or modifies, as the guard names
# them (is_test_file, local/lib/guard.sh: a helper named like ava's test-utils.js is no test, unless
# the base runs ava). Shell suites in tests/ can use the base repo’s test-cmd.
changed_tests() {
  local TP_AVA f; TP_AVA="$(ava_repo "$1" "$2")"
  gitn -C "$1" diff --no-renames --name-only --diff-filter=AM "$2" "$3" | while IFS= read -r f; do
    case "$f" in tests/*.sh|*/tests/*.sh) printf '%s\n' "$f" ;;
      *) if is_test_file "$f"; then printf '%s\n' "$f"; fi ;;
    esac
  done
}

# Files a test may read that the change adds (data, fixtures, snapshots) go into the base tree too:
# without them a test fails on base for want of its own fixture, not of the change. Not these:
# the stack's code and build files, and the runner's own settings.
CODE_FILE='\.(go|py|pyi|pyx|pxd|[cm]?[jt]sx?|java|kt|kts|scala|groovy|rs|rb|php|c|h|cc|cpp|hpp|cs|swift|vue|svelte|sh)$|(^|/)(go\.(mod|sum|work)|package(-lock)?\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-(lock|workspace)\.yaml|bun\.lockb?|pyproject\.toml|setup\.cfg|requirements[^/]*\.txt|uv\.lock|poetry\.lock|Pipfile(\.lock)?|Cargo\.(toml|lock)|tsconfig[^/]*\.json|\.babelrc|babel\.config\.[^/]*|[^/]*\.config\.[cm]?[jt]s|pytest\.ini|tox\.ini|\.npmrc|\.yarnrc(\.yml)?|\.(python|node)-version|\.nvmrc|\.tool-versions)$|^\.ticket-to-pr/'

# red_tree <work> <base> <tree> <dir> <test files>: the base commit in <dir>, with the change's test
# files, the non-code files it adds, and the test infrastructure it adds or changes: conftest.py
# and code in a test folder (tests/helpers.py; test_kind, local/lib/guard.sh). Never the code
# under test: without a new fixture, a new test fails on base for want of the fixture.
red_tree() {
  local work="$1" base="$2" tree="$3" dir="$4" files="$5" f
  git -C "$work" archive "$base" | tar -x -C "$dir"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    mkdir -p "$dir/$(dirname -- "$f")"; git -C "$work" show "$tree:$f" > "$dir/$f"
  done < <(printf '%s\n' "$files"; gitn -C "$work" diff --no-renames --name-only --diff-filter=A "$base" "$tree" | grep -vE "$TEST_FILE|$CODE_FILE"
           gitn -C "$work" diff --no-renames --name-only --diff-filter=AM "$base" "$tree" | while IFS= read -r f; do
             case "$f" in (conftest.py|*/conftest.py) echo "$f" ;; (*) [ "$(test_kind "$f")" != helper ] || echo "$f" ;; esac; done)
}

# go_test_cmd <dir> <red: 0|1> <files...>: go test on the files' packages, run from each file's
# nearest go.mod (a nested module is not a package of the root one). With red=1: -json, and only
# the tests the files define. Fails unless every file is Go and inside a module.
go_test_cmd() {
  local dir="$1" red="$2" f d m rel pairs="" cmd all="" n=0 names pkgs flags; shift 2
  [ "$#" -gt 0 ] || return 1   # no test file: no command (a do-nothing run would read as a pass)
  for f in "$@"; do
    case "$f" in *.go) ;; *) return 1 ;; esac
    m="$(dirname -- "$f")"
    while [ "$m" != . ] && [ ! -f "$dir/$m/go.mod" ]; do m="$(dirname -- "$m")"; done
    [ -f "$dir/$m/go.mod" ] || return 1
    pairs="$pairs$m	$f
"
  done
  while IFS= read -r m; do
    pkgs="" names="" flags=""
    while IFS= read -r f; do
      d="$(dirname -- "$f")"
      if [ "$m" = . ]; then rel="$d"; else rel="${d#"$m"}"; rel="${rel#/}"; fi
      pkgs="$pkgs$(sh_quote "./${rel:-.}")
"
      [ "$red" = 0 ] || names="$names$(grep -oE '^func (Test|Example|Fuzz)[A-Za-z0-9_]*' "$dir/$f" | sed 's/^func //')
"
    done < <(printf '%s' "$pairs" | awk -F'\t' -v m="$m" '$1 == m { print $2 }')
    pkgs="$(printf '%s' "$pkgs" | sort -u | tr '\n' ' ')"
    names="$(printf '%s' "$names" | grep -vx -e '' -e TestMain | sort -u | paste -sd'|' -)"
    # shellcheck disable=SC2016  # quoted for the box's shell
    [ "$red" = 0 ] || flags="-json ${names:+-run '^($names)\$' }"
    cmd="go test -count=1 $flags$pkgs"
    [ "$m" = . ] || cmd="(cd $(sh_path "$m") && $cmd)"
    all="$all$cmd || s=1; "; n=$((n + 1))
  done < <(printf '%s' "$pairs" | cut -f1 | sort -u)
  # One module: its command alone. Several: each runs, and the whole fails if any did.
  # shellcheck disable=SC2016  # $s is the box's
  if [ "$n" = 1 ]; then printf '%s' "$cmd"; else printf 's=0; %s(exit $s)' "$all"; fi
}

# py_install <dir>: the Python gate's install (stacks/python/check.sh), as a shell string: uv.lock,
# else every requirements*.txt, the project with its test extras, and pyproject's dependency groups
# (a pytest-cov that tox.ini's addopts need comes from one of these).
py_install() {
  local gs=""
  [ ! -f "$1/pyproject.toml" ] || gs="$(awk '/^[ \t]*\[/ { on = ($0 ~ /^[ \t]*\[dependency-groups\][ \t]*(#.*)?$/); next }
    on && /^[ \t]*["'"'"']?[A-Za-z0-9][A-Za-z0-9._-]*["'"'"']?[ \t]*=/ { sub(/^[ \t]*/, ""); sub(/[ \t]*=.*/, ""); gsub(/["'"'"']/, ""); printf " --group %s", $0 }' "$1/pyproject.toml")"
  # shellcheck disable=SC2016  # the box's $f
  printf 'if [ -f uv.lock ]; then uv sync -q --frozen --all-extras --all-groups; else uv venv -q --allow-existing .venv && { for f in requirements*.txt; do [ ! -f "$f" ] || uv pip install -q -r "$f"; done; [ ! -f pyproject.toml ] && [ ! -f setup.py ] || uv pip install -q -e ".[dev,test,tests,testing]" || uv pip install -q -e .; %s}; fi; ' \
    "${gs:+uv pip install -q$gs || true; }"
}

# py_test_cmd <dir> <files...>: install, then pytest on the files.
py_test_cmd() {
  local dir="$1"; shift
  printf '%s. .venv/bin/activate; python -c "import pytest" 2>/dev/null || uv pip install -q pytest; python -m pytest -q -p no:cacheprovider %s' "$(py_install "$dir")" "$(sh_paths "$@")"
}

# py_repo <dir>: whether the root has a Python marker (what test_cmd has always taken as pytest's).
py_repo() { [ -f "$1/pyproject.toml" ] || [ -f "$1/setup.py" ] || ls "$1"/requirements*.txt >/dev/null 2>&1; }

# test_cmd <dir> <files...>: the command that runs these test files in <dir>, as a shell string.
test_cmd() {
  local dir="$1"; shift
  if [ -f "$dir/.ticket-to-pr/test-cmd" ]; then printf '%s %s' "$(head -1 "$dir/.ticket-to-pr/test-cmd")" "$(sh_paths "$@")"; return; fi
  go_test_cmd "$dir" 0 "$@" && return
  if py_repo "$dir"; then py_test_cmd "$dir" "$@"; return; fi
  if [ -f "$dir/package.json" ]; then node_test_cmd "$dir" . "$@"; return; fi
  return 1
}

# up_dir <dir> <file> <marker>: the folder of <file> or the nearest one above it (. for the root)
# that holds <marker>; fails when none does.
up_dir() {
  local m; m="$(dirname -- "$2")"
  while [ ! -f "$1/$m/$3" ]; do [ "$m" != . ] || return 1; m="$(dirname -- "$m")"; done
  printf '%s' "$m"
}

# js_pkg <dir> <file>: the folder a JS test file runs from: the nearest package.json above it that has
# a test script (a nested one with none, only {"type":"commonjs"}, or npm init's placeholder
# "echo ... && exit 1" is skipped); when none has, the root's package.json unless the repo is a Python
# one; fails when there is none.
js_pkg() {
  local m; m="$(dirname -- "$2")"
  while :; do
    if [ -f "$1/$m/package.json" ] && jq -e '(.scripts.test | type) == "string" and (.scripts.test | test("^echo .*exit 1$") | not)' "$1/$m/package.json" >/dev/null 2>&1; then printf '%s' "$m"; return; fi
    [ "$m" != . ] || break
    m="$(dirname -- "$m")"
  done
  [ -f "$1/package.json" ] && ! py_repo "$1" && printf '.'
}

# js_barred <dir> <package folder> <file, relative to the package>: whether the package's runner cannot be
# given that name: old pnpm (8.15, 9.0) hands the arguments to a second shell in double quotes, where "$" and
# a backtick act; node --test reads a name that starts with a dash as its own option (even as ./-d.test.js).
js_barred() {
  if [[ "$3" == *[\$\`]* ]] && [ -f "$1/$(js_lock "$1" "$2")/pnpm-lock.yaml" ]; then return 0; fi
  [[ "$3" == -* ]] && [[ " $(js_script "$1" "$2") " == *" --test "* ]]
}

# js_group <dir> <file>: js, or none when no package takes the file or its runner cannot be given its name (js_barred).
js_group() {
  local pkg rel; pkg="$(js_pkg "$1" "$2")" || { echo none; return; }
  if [ "$pkg" = . ]; then rel="$2"; else rel="${2#"$pkg"/}"; fi
  if js_barred "$1" "$pkg" "$rel"; then echo none; else echo js; fi
}

# test_group <dir> <file>: go | py | js | none: the runner a changed test file gets. Go needs a go.mod
# above it, Python a marker at the root, JS a package.json above it (js_pkg); anything else has no runner.
test_group() {
  case "$2" in
    *.go) up_dir "$1" "$2" go.mod >/dev/null && echo go || echo none ;;
    *.py) py_repo "$1" && [[ "$2" != *[\[\]]* ]] && echo py || echo none ;;   # pytest refuses "[" in a path
    *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.mts|*.cts) js_group "$1" "$2" ;;
    *) echo none ;;
  esac
}

# red_cmd <dir> <files...>: the command that runs the change's test files on the base tree. Go, Python
# and JS files each get their own command (pytest given a Go or JS file runs nothing at all); all
# run, and the whole fails if any did. With more than one group, or a file no runner takes, each
# group's output follows a "::tp-red:: group <name>" line (on a line of its own: a newline first), for
# red_idle to read. A test could print such a line too, to move its lines to another group; the files
# no runner takes are never read from the log: red_norun names them on the host.
red_cmd() {
  local dir="$1" f n=0 alone out="" cmd; shift
  local go=() py=() js=() none=()
  if [ -f "$dir/.ticket-to-pr/test-cmd" ]; then test_cmd "$dir" "$@"; return; fi
  for f in "$@"; do
    case "$(test_group "$dir" "$f")" in go) go+=("$f") ;; py) py+=("$f") ;; js) js+=("$f") ;; *) none+=("$f") ;; esac
  done
  n=$(( (${#go[@]} > 0) + (${#py[@]} > 0) + (${#js[@]} > 0) ))
  if [ "$n" = 0 ]; then
    for f in "$@"; do case "$f" in *.sh) return 1 ;; esac; done
    test_cmd "$dir" "$@"; return
  fi
  alone=$(( n == 1 && ${#none[@]} == 0 ))
  if [ "${#go[@]}" != 0 ]; then cmd="$(go_test_cmd "$dir" 1 "${go[@]}")" || return 1; out="$out echo; echo '::tp-red:: group go'; ( $cmd) || s=1;"; fi
  if [ "${#py[@]}" != 0 ]; then cmd="$(py_test_cmd "$dir" "${py[@]}")" || return 1; out="$out echo; echo '::tp-red:: group py'; ( $cmd) || s=1;"; fi
  if [ "${#js[@]}" != 0 ]; then cmd="$(js_test_cmds "$dir" "${js[@]}")" || return 1; out="$out echo; echo '::tp-red:: group js'; ( $cmd) || s=1;"; fi
  if [ "$alone" = 1 ]; then printf '%s' "$cmd"; return; fi
  # shellcheck disable=SC2016  # $s is the box's
  printf 's=0;%s (exit $s)' "$out"
}

# red_none <dir> <files...>: the test files no runner takes, one line; nothing with a repo's own test-cmd.
# Worked out here, not read from the box's log.
red_none() {
  local dir="$1" f left=""; shift
  [ ! -f "$dir/.ticket-to-pr/test-cmd" ] || return 0
  for f in "$@"; do [ "$(test_group "$dir" "$f")" != none ] || left="$left${left:+ }$f"; done
  printf '%s' "$left"
}

# red_norun <dir> <files...>: red_none, when others have a runner (red_cmd splits the files); nothing otherwise.
red_norun() {
  local dir="$1" left; shift
  left="$(red_none "$dir" "$@")"
  [ "$left" = "$*" ] || printf '%s' "$left"
}

# js_test_cmds <dir> <files...>: node_test_cmd for each package.json folder that holds some of the
# files, run from there with paths relative to it. Several: each runs, and the whole fails if any did.
js_test_cmds() {
  local dir="$1" f p rel pkgs="" cmd all="" n=0 files; shift
  for f in "$@"; do pkgs="$pkgs$(js_pkg "$dir" "$f")	$f
"; done
  while IFS= read -r p; do
    files=()
    while IFS= read -r f; do
      if [ "$p" = . ]; then rel="$f"; else rel="${f#"$p"/}"; fi
      files+=("$rel")
    done < <(printf '%s' "$pkgs" | awk -F'\t' -v p="$p" '$1 == p { print $2 }')
    cmd="$(node_test_cmd "$dir" "$p" "${files[@]}")"; all="$all( $cmd) || s=1; "; n=$((n + 1))
  done < <(printf '%s' "$pkgs" | cut -f1 | sort -u)
  # shellcheck disable=SC2016  # $s is the box's
  if [ "$n" = 1 ]; then printf '%s' "$cmd"; else printf 's=0; %s(exit $s)' "$all"; fi
}

# js_lock <dir> <package folder>: the folder of the lockfile the package uses: its own or the nearest one
# above it, where a workspace keeps its only one; the package folder when there is none.
js_lock() {
  local lk="$2"
  while [ ! -f "$1/$lk/pnpm-lock.yaml" ] && [ ! -f "$1/$lk/yarn.lock" ] && [ ! -f "$1/$lk/package-lock.json" ] && [ ! -f "$1/$lk/npm-shrinkwrap.json" ]; do
    [ "$lk" != . ] || { lk="$2"; break; }
    lk="$(dirname -- "$lk")"
  done
  printf '%s' "$lk"
}

# js_script <dir> <package folder>: the package's test script (what the runner is read from). A script that
# only calls another script of the package (npm run unit, pnpm unit, yarn unit) gives that one: one step, no more.
js_script() {
  local s re='^(npm run|pnpm run|pnpm|yarn run|yarn)( -s| --silent)? +([A-Za-z0-9:_.-]+)$' next
  s="$(jq -r '.scripts.test // empty' "$1/$2/package.json" 2>/dev/null)"
  if [[ "$s" =~ $re ]]; then
    next="$(jq -r --arg k "${BASH_REMATCH[3]}" '.scripts[$k] // empty | strings' "$1/$2/package.json" 2>/dev/null)"
    [ -z "$next" ] || s="$next"
  fi
  printf '%s\n' "$s"
}

# js_regex_names <dir> <package folder> <files...>: the names as the package's runner reads them, one
# per line, read from the test script: jest takes each as a regular expression, so its own characters
# are escaped (a "." stays: it matches itself); node --test takes a glob, so "[" is written "?" (npm and yarn 1 pass the name on unquoted, which turns "[[]" back into "[");
# vitest and the rest take a name as it is.
js_regex_names() {
  local dir="$1" pkg="$2" f script; shift 2
  script="$(js_script "$dir" "$pkg")"
  for f in "$@"; do
    if [[ "$script" == *jest* && "$script" != *vitest* ]]; then printf '%s\n' "$f" | sed 's/[][(){}*+?^$|\\]/\\&/g'
    elif [[ " $script " == *" --test "* ]]; then printf '%s\n' "${f//\[/?}"   # node --test reads a name as a glob
    else printf '%s\n' "$f"; fi
  done
}

# js_report <dir> <package folder>: with RED_REPORT=1 (red on base), the arguments that make the package's
# runner name each test: a JSON report for jest and vitest (read from the box as <run>/red*-js-*.json), TAP
# for mocha and ava. Arguments reach the script's last command, so only that one is looked at. node --test
# names its tests as it is; any other runner gets nothing, and its tests cannot be matched.
js_report() {
  [ "${RED_REPORT:-0}" = 1 ] || return 0
  local s out; s="$(js_script "$1" "$2")"; s="${s##*[;&|]}"; s=" ${s//\// } "
  out="\"\$TP_RED_DIR/js-$(printf '%s' "$2" | cksum | cut -d' ' -f1).json\""
  case "$s" in
    *" vitest "*) printf ' --reporter=default --reporter=json --outputFile.json=%s' "$out" ;;
    *" jest "*) printf ' --json --outputFile=%s' "$out" ;;
    *" mocha "*) printf ' --reporter tap' ;;
    *" ava "*) printf ' --tap' ;;
  esac
}

# node_test_cmd <dir> <package folder> <files...>: install with the repo's package manager (its
# lockfile says which: the package folder's or the nearest one above it, where a workspace keeps
# its only one; pnpm and yarn through the image's corepack), then its test script on the files,
# run from the package folder (. for the root), each file one quoted word. Fails for a name js_barred.
node_test_cmd() {
  local pre='' dir="$1" pkg="$2" lk inst tst f names=() list; shift 2
  for f in "$@"; do ! js_barred "$dir" "$pkg" "$f" || return 1; done
  while IFS= read -r f; do names+=("$f"); done < <(js_regex_names "$dir" "$pkg" "$@")
  list="$(sh_paths ${names[@]+"${names[@]}"})$(js_report "$dir" "$pkg")"
  lk="$(js_lock "$dir" "$pkg")"
  if [ -f "$dir/$lk/pnpm-lock.yaml" ]; then
    pre='export COREPACK_ENABLE_DOWNLOAD_PROMPT=0; '; inst='pnpm install --frozen-lockfile --ignore-scripts'; tst="pnpm test $list"
  elif [ -f "$dir/$lk/yarn.lock" ]; then
    # Yarn 1 and Yarn 2+ spell a frozen install and no scripts differently.
    pre='export COREPACK_ENABLE_DOWNLOAD_PROMPT=0; '; inst='if yarn --version | grep -q "^1\."; then yarn install --frozen-lockfile --ignore-scripts; else YARN_ENABLE_SCRIPTS=false yarn install --immutable; fi'; tst="yarn test $list"
  elif [ -f "$dir/$lk/package-lock.json" ] || [ -f "$dir/$lk/npm-shrinkwrap.json" ]; then
    inst='npm ci --ignore-scripts -s'; tst="npm test -s -- $list"
  else
    inst='npm install --ignore-scripts --no-audit --no-fund -s'; tst="npm test -s -- $list"
  fi
  [ "$lk" = . ] || inst="(cd $(sh_path "$lk") && $inst)"
  [ "$pkg" = . ] || tst="(cd $(sh_path "$pkg") && $tst)"
  printf '%s%s && %s' "$pre" "$inst" "$tst"
}

# red_run <side> <dir> <run> <net> <command> [docker args...]: the changed tests' command in a box, in
# <dir> as a repo of one commit; <dir> is gone afterwards. Leaves <run>/<side>.log, <side>.status and the
# reports its runners wrote: <side>-junit.xml, <side>-js-*.json. Returns the command's status.
red_run() {
  local side="$1" dir="$2" run="$3" net="$4" cmd="$5" status=0 f; shift 5
  rm -f "$run/$side-junit.xml" "$run/$side"-js-*.json
  git -C "$dir" init -q && git -C "$dir" add -A && git -C "$dir" -c user.name=tp -c user.email=tp@local -c commit.gpgsign=false commit -qm base
  mkdir -p "$run/$side-home"
  # pytest, however the command starts it, writes a JUnit report: where a failure reads as a test's.
  # shellcheck disable=SC2016  # expanded in the box
  box "tp-red-$(basename "$run")" "$dir" "$run/$side-home" "$net" "$GATE_TIMEOUT" "$@" -- \
    bash -c 'mkdir -p .tp-red; export TP_RED_DIR="$PWD/.tp-red"; export PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} --junitxml=$TP_RED_DIR/junit.xml"; '"$cmd" \
    > "$run/$side.log" 2>&1 || status=$?
  # The box wrote .tp-red: a link there (junit.xml -> a file of this Mac) is not followed out of it.
  for f in "$dir/.tp-red/junit.xml" "$dir"/.tp-red/js-*.json; do
    if [ -L "$dir/.tp-red" ] || [ -L "$f" ]; then say "warning: red on base: the test run left a link as its $(case "$f" in (*.xml) echo JUnit ;; (*) echo JSON ;; esac) report: not read"; [ ! -L "$dir/.tp-red" ] || break
    elif [ -f "$f" ]; then cp "$f" "$run/$side-${f##*/}"; fi
  done
  rm -rf "$dir"; echo "$status" > "$run/$side.status"
  return "$status"
}

# red_on_base <work> <base> <tree> <run> <net> [docker args...]: prints one line:
#   red            a changed test runs and fails on the base commit (what we want); "(no runner for: files)"
#                  names test files no runner took, which did not run
#   red (new API)  the tests fail to build or import on base only for names the change adds, or Go
#                  functions and methods whose signature it changes
#   green          they pass on the base commit, each group (Go, Python, JS) running a test: they do not test the change
#   none           the change touches no test file
#   unknown (why)  no test command, no test ran (red_ran_nothing), or the run failed some other way (a
#                  build or environment error, no test result): not judged; red_note says so on the PR
red_on_base() {
  local work="$1" base="$2" tree="$3" run="$4" net="$5"; shift 5
  local files dir="$run/redbase" cmd norun none status=0 TP_AVA
  # shellcheck disable=SC2034  # read by test_kind (guard.sh) in red_tree
  TP_AVA="$(ava_repo "$work" "$base")"
  files="$(changed_tests "$work" "$base" "$tree")"
  [ -n "$files" ] || { echo none; return; }
  rm -rf "$dir"; rm -f "$run"/redbase-junit.xml "$run"/redbase-js-*.json "$run/red-proof"; mkdir -p "$dir"
  red_tree "$work" "$base" "$tree" "$dir" "$files"
  norun="$(lines_run red_norun "$dir" "$files")"
  if ! cmd="$(RED_REPORT=1; lines_run red_cmd "$dir" "$files")"; then
    none="$(lines_run red_none "$dir" "$files")"; rm -rf "$dir"
    if [ -n "$none" ]; then echo "unknown (no runner for: $none)"; else echo "unknown (no test command)"; fi
    return
  fi
  red_run redbase "$dir" "$run" "$net" "$cmd" "$@" || status=$?
  red_result "$status" "$run/redbase.log" "$run/redbase-junit.xml" "$work" "$base" "$tree" "$norun"
}

# red_groups <dir> <files...>: whose results a run of these files holds, for redcases.py: go, py, js, or
# custom for a repo's own test-cmd.
red_groups() {
  local dir="$1" f; shift
  if [ -f "$dir/.ticket-to-pr/test-cmd" ]; then echo custom; return; fi
  for f in "$@"; do test_group "$dir" "$f"; done | sort -u | grep -vx none | paste -sd, -
}

# red_confirm <red on base's word> <work> <base> <tree> <run> <net> [docker args...]: after a red: the same
# test files, by the same rules, on the change itself. A test that failed on the base must now pass, matched
# by its name (redcases.py): a crash, a printed marker or a failure of something else is no such test. Prints
# the word as it was, the tests' names in <run>/red-proof; or "unknown (why)".
red_confirm() {
  local word="$1" work="$2" base="$3" tree="$4" run="$5" net="$6" files dir cmd groups status=0 said TP_AVA; shift 6
  dir="$run/redhead"
  # shellcheck disable=SC2034  # read by test_kind and is_test_file (guard.sh)
  TP_AVA="$(ava_repo "$work" "$base")"
  files="$(changed_tests "$work" "$base" "$tree")"
  rm -rf "$dir"; rm -f "$run/red-proof"; mkdir -p "$dir"
  git -C "$work" archive "$tree" | tar -x -C "$dir"
  # The repo's own command as the base has it: never the change's.
  rm -f "$dir/.ticket-to-pr/test-cmd"
  if git -C "$work" cat-file -e "$base:.ticket-to-pr/test-cmd" 2>/dev/null; then
    mkdir -p "$dir/.ticket-to-pr"; git -C "$work" show "$base:.ticket-to-pr/test-cmd" > "$dir/.ticket-to-pr/test-cmd"
  fi
  groups="$(lines_run red_groups "$dir" "$files")"
  if ! cmd="$(RED_REPORT=1; lines_run red_cmd "$dir" "$files")"; then rm -rf "$dir"; echo "unknown (no test command with the change)"; return; fi
  red_run redhead "$dir" "$run" "$net" "$cmd" "$@" || status=$?
  said="$(python3 "$RED_CASES" "$word" "$groups" "$run/redbase" "$(cat "$run/redbase.status")" "$run/redhead" "$status" 2>"$run/redcases.log")" || said=""
  case "$said" in
    proven$'\n'*) printf '%s\n' "${said#*$'\n'}" > "$run/red-proof"; printf '%s\n' "$word" ;;
    "not proven"$'\n'*) printf 'unknown (%s)\n' "${said#*$'\n'}" ;;
    *) echo "unknown (the test results could not be read)" ;;
  esac
}

# red_proof_text <run> <red on base's word> <commit>: for the PR: the tests red_confirm matched (three by name,
# the rest counted) and the commit; nothing when there are none.
red_proof_text() {
  [ -s "$1/red-proof" ] || return 0
  local n name list="" was="fails without the change and passes with it"
  n="$(wc -l < "$1/red-proof" | tr -d ' ')"
  case "$2" in "red (new API"*) was="cannot run without the change and passes with it" ;; esac
  while IFS= read -r name; do list="$list${list:+, }$(code_span "$name")"; done < <(head -3 "$1/red-proof")
  [ "$n" -le 3 ] || list="$list and $((n - 3)) more"
  [ "$n" = 1 ] || { was="${was/fails/fail}"; was="${was/passes/pass}"; }
  printf ' %s %s (commit %s).' "$list" "$was" "$3"
}

# red_proof_row <run>: the matched tests as a row of the run's record; nothing when there are none.
red_proof_row() { [ ! -s "$1/red-proof" ] || record_row red_proof "$(paste -sd';' - < "$1/red-proof")"; }

# red_result <exit status> <log> <junit> <work> <base> <tree> [<files no runner took>]: the result
# line for a finished run. The files no runner took (red_norun, from the host) are named: after red, or
# in place of green, or after another reason for unknown.
red_result() {
  local status="$1" log="$2" junit="$3" norun="${7:-}" v idle
  if [ "$status" != 0 ]; then
    v="$(red_judge "$log" "$junit" "$4" "$5" "$6")"
    if [ -n "$norun" ]; then
      case "$v" in
        red) v="red (no runner for: $norun)" ;;
        "red (new API)") v="red (new API, no runner for: $norun)" ;;
        unknown*) v="${v%)}; no runner for: $norun)" ;;
      esac
    fi
    printf '%s\n' "$v"; return
  fi
  idle="$(red_idle "$log" "$junit")"
  if [ -n "$idle" ]; then echo "unknown ($idle${norun:+; no runner for: $norun})"
  elif [ -n "$norun" ]; then echo "unknown (no runner for: $norun; the others pass on base)"
  else echo green; fi
}

# red_idle <log> <junit>: for a run that passed, why it says no test ran, or nothing. With
# "::tp-red:: group" lines each group's part of the log is read alone, and a group that ran nothing
# is named (the JUnit report is Python's); without them the whole log is.
red_idle() {
  local g seg name out="" why="each was skipped, or left out by a build tag"
  if ! grep -q '^::tp-red:: group ' "$1"; then
    ! red_ran_nothing "$1" "$2" || echo "none of the changed tests ran there: $why"
    return 0
  fi
  for g in go py js; do
    grep -qx "::tp-red:: group $g" "$1" || continue
    seg="$1.$g"; awk -v g="$g" '/^::tp-red:: /{ on = ($0 == "::tp-red:: group " g); next } on' "$1" > "$seg"
    if red_ran_nothing "$seg" "$([ "$g" = py ] && echo "$2")"; then
      case "$g" in go) name=Go ;; py) name=Python ;; *) name=JS ;; esac
      out="$out${out:+; }the $name tests ran nothing there: $why"
    fi
    rm -f "$seg"
  done
  printf '%s' "$out"
}

# red_ran_nothing <log> <junit>: whether a run that passed says itself that no test ran: a JUnit
# report whose every test was skipped, go test -json with no test's pass, or both. A runner that
# reports neither is taken at its exit status. JS: node:test's and TAP's "pass 0", and the summary line
# of jest ("Tests:") or vitest ("Tests") with no "passed" in it. Another JS runner's summary is not known.
red_ran_nothing() {
  local said=1 plain
  plain="$(no_ansi < "$1" 2>/dev/null || cat "$1")"
  if grep -qE '^(ℹ|#) pass [0-9]+$' <<<"$plain"; then
    ! grep -qE '^(ℹ|#) pass [1-9]' <<<"$plain" || return 1
    said=0
  elif grep -qE '^[[:space:]]*Tests:?[[:space:]]+[0-9]' <<<"$plain"; then
    ! grep -E '^[[:space:]]*Tests:?[[:space:]]+[0-9]' <<<"$plain" | grep -q passed || return 1
    said=0
  fi
  if [ -f "$2" ]; then
    [ "$(grep -o '<testcase' "$2" | wc -l)" -le "$(grep -o '<skipped' "$2" | wc -l)" ] || return 1
    said=0
  fi
  if grep -q '^{.*"Action":"' "$1"; then
    ! grep -qE '"Action":"pass"[^}]*"Test":"' "$1" || return 1
    said=0
  fi
  return "$said"
}

# no_ansi: stdin without the colour and cursor codes a test runner prints (vitest's "Tests  1 failed"
# is bold red even in the box), which would hide a result from the patterns that read the log.
no_ansi() { LC_ALL=C sed $'s/\x1b\\[[0-9;?]*[ -/]*[@-~]//g'; }

# red_judge <log> <junit> <work> <base> <tree>: what a failed run on base means: red, red (new
# API) or unknown (...).
red_judge() {
  local plain="$1.plain" v
  no_ansi < "$1" > "$plain" 2>/dev/null || cp "$1" "$plain"
  v="$(red_judged "$plain" "$2" "$3" "$4" "$5")"; rm -f "$plain"; printf '%s\n' "$v"
}
red_judged() {  # red_judged <log without colours> <junit> <work> <base> <tree>
  local log="$1" junit="$2" work="$3" base="$4" tree="$5" names n failed="" added="" code consts=""
  # Names the base lacks, or has with another signature (Go): Go's build errors, Python's import, attribute and name errors, JS's
  # "X is not a function / not defined", missing ES exports and TypeScript's missing names, and
  # modules (Python's, and JS's by path: "Cannot find module './x'"; a package's is the box's setup).
  names="$( { grep -oE 'undefined: [A-Za-z_][A-Za-z0-9_.]*|has no field or method [A-Za-z_][A-Za-z0-9_]*|unknown field [A-Za-z_][A-Za-z0-9_]*' "$log" | sed -E 's/.* //; s/.*\.//'
              grep -oE '(too many|not enough) arguments in call to [A-Za-z_][A-Za-z0-9_.]*|\((wrong type for|missing) method [A-Za-z_][A-Za-z0-9_]*|but [A-Za-z_][A-Za-z0-9_.]* returns [0-9]+ value' "$log" | sed -E 's/ returns .*//; s/.* //; s/.*\.//'
              grep -oE "(has no attribute|cannot import name|NameError: name) '[A-Za-z_][A-Za-z0-9_]*'" "$log" | sed -E "s/.* '//; s/'\$//"
              grep -oE "No module named '[A-Za-z_][A-Za-z0-9_.]*'" "$log" | sed -E "s/.* '//; s/'\$//; s/^/module:/"
              grep -oE '[A-Za-z0-9_$.]+\)? is not (a function|a constructor|defined)' "$log" | sed -E 's/\)? is not .*//; s/.*\.//'
              grep -oE "(does not provide an export named|has no exported member( named)?|Cannot find name) '[A-Za-z_][A-Za-z0-9_]*'" "$log" | sed -E "s/.* '//; s/'\$//"
              grep -oE "Cannot find module '[./][^']*'|Failed to resolve import \"[./][^\"]*\"" "$log" | sed -E "s/^[^'\"]*['\"]//; s/['\"]\$//; s/^/jsmod:/"
            } | sort -u)"
  # A test that ran and failed: go test (text or -json), pytest's report, jest, vitest, mocha,
  # node:test's summary and TAP ("ℹ fail 1", "# fail 1", "not ok 1"), ava's ("1 test failed").
  if grep -qE '"Action":"fail"[^}]*"Test":"|^[[:space:]]*--- FAIL: |Tests:?[[:space:]]+[0-9]+ failed|[0-9]+ failing|^[[:space:]]*[1-9][0-9]* tests? failed|^(ℹ|#) fail [1-9]|^[[:space:]]*not ok [0-9]' "$log" \
     || { [ -f "$junit" ] && grep -q '<failure' "$junit"; } || red_shell_failed "$log"; then failed=1; fi
  if [ -n "$names" ]; then
    # The change's code: every file but its tests (a test helper is code its tests lean on).
    code="$(gitn -C "$work" diff --no-renames --name-only "$base" "$tree" | grep -vxF -f <(changed_tests "$work" "$base" "$tree"; echo /) || true)"
    # shellcheck disable=SC2086  # one path per word: the repo's own file names
    [ -z "$code" ] || added="$(git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames -U0 "$base" "$tree" -- $code | grep -E '^\+' | grep -vE '^\+\+\+ ')"
    consts="$(go_const_names "$work" "$base" "$tree" "$code")"
    # Every missing name must be one the change's code (not its tests) defines.
    while IFS= read -r n; do
      case "$n" in
        module:*) n="$(printf '%s' "${n#module:}" | tr . /)"
                  printf '%s\n' "$code" | grep -qE "(^|/)$n(\.py|/__init__\.py)\$" || { names=""; break; } ;;
        jsmod:*) js_module_added "${n#jsmod:}" "$code" || { names=""; break; } ;;
        *[!A-Za-z0-9_]*|'') names=""; break ;;
        # A definition: Go, Python, JS (function, method, export list, exports.n =) and the like; or a
        # name alone in a Go const block the change adds to (iota's).
        *) grep -qxF "$n" <<<"$consts" || grep -qE "^\+.*\b(func|def|class|type|var|const|interface|struct|enum|fn|let|val|function\*?)[[:space:]]+(\([^)]*\)[[:space:]]*)?${n}\b|^\+[[:space:]]*${n}[[:space:]]*(:?=|:|[[:space:]]+[A-Za-z*([])|^\+[[:space:]]*((static|async|get|set|public|private|protected)[[:space:]]+)*${n}[[:space:]]*\([^)]*\)[[:space:]]*(:[^{]*)?\{|^\+.*\.${n}[[:space:]]*=[^=]|^\+.*\b(export|exports)\b.*[{,][[:space:]]*([A-Za-z_][A-Za-z0-9_]*[[:space:]]+as[[:space:]]+)?${n}[[:space:]]*[,}]" <<<"$added" \
             || { names=""; break; } ;;
      esac
    done <<< "$names"
    [ -z "$names" ] || { echo "red (new API)"; return; }
  fi
  if [ -n "$failed" ]; then echo red; else echo "unknown (no test failed: a build or environment error)"; fi
}

# red_shell_failed <log>: whether a shell suite's own "FAIL name" line is there. Not go's "FAIL<tab>package"
# and not jest's "FAIL a.test.js", which it also prints for a file that could not run.
red_shell_failed() { grep -E '^FAIL +[^[:space:]]' "$1" | grep -qvE '^FAIL +[^[:space:]]+\.[cm]?[jt]sx?( |$)'; }

# go_const_names <work> <base> <tree> <changed code paths>: the names the change adds at the top level
# of a Go const ( ... ), var ( ... ) or struct { ... } block, one per line. In a const block a constant
# after the first stands alone (iota's implicit repetition), so no `const` or `=` marks it; in a struct
# a field is `A, B int`, `In <-chan int` or an embedded `Base`, `*Base`, `pkg.Base`. The same name
# alone elsewhere, or inside a literal in the block (deeper than its top level), is no definition.
go_const_names() {
  local gofiles; gofiles="$(grep '\.go$' <<<"$4" || true)"
  [ -n "$gofiles" ] || return 0
  # shellcheck disable=SC2086  # one path per word: the repo's own file names
  git -C "$1" diff --no-ext-diff --no-textconv --no-color --no-renames -U1000000 "$2" "$3" -- $gofiles | awk '
    function clean(s,   out, i, n, ch, q) {
      n = length(s)
      if (n > 10000) return ""   # generated: no definition worth the time
      if (!inblk && !inraw && s !~ /["\047`]|\/\/|\/\*/) return s
      out = ""; i = 1
      while (i <= n) {
        ch = substr(s, i, 1)
        if (inraw) { if (ch == "`") inraw = 0; i++; continue }
        if (inblk) { if (substr(s, i, 2) == "*/") { inblk = 0; i += 2 } else i++; continue }
        if (substr(s, i, 2) == "/*") { inblk = 1; out = out " "; i += 2; continue }
        if (ch == "`") { inraw = 1; out = out " "; i++; continue }
        if (substr(s, i, 2) == "//") break
        if (ch == "\"" || ch == "\047") {
          q = ch; i++
          while (i <= n && substr(s, i, 1) != q) { if (substr(s, i, 1) == "\\") i++; i++ }
          i++; out = out " "; continue
        }
        out = out ch; i++
      }
      return out
    }
    /^diff / { hunk = 0; kind = ""; inblk = 0; inraw = 0; next }
    /^@@/ { hunk = 1; kind = ""; inblk = 0; inraw = 0; next }
    !hunk || /^-/ { next }
    { t = substr($0, 2); sub(/\r$/, "", t); t = clean(t) }
    kind == "" && t ~ /^[ \t]*(const|var)[ \t]*\([ \t]*$/ { kind = "v"; depth = 0; next }
    kind == "" && t ~ /struct[ \t]*\{[ \t]*$/ { kind = "s"; depth = 0; next }
    kind == "" { next }
    depth == 0 && t ~ /^[ \t]*[)}]/ { kind = ""; next }
    { u = t; if (kind == "v") sub(/=.*/, "", t) }
    depth == 0 && /^\+/ {
      if (kind == "s" && t ~ /^[ \t]*\*?[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)?(\[[^]]*\])?[ \t]*$/) {
        sub(/\[.*/, "", t); gsub(/[ \t*]/, "", t); sub(/.*\./, "", t); print t
      } else if (match(t, /^[ \t]*[A-Za-z_][A-Za-z0-9_]*/)) {
        # The names before the type: one, or `A, B`; a comma later (a func field'"'"'s parameters) is no name.
        p = substr(t, 1, RLENGTH); t = substr(t, RLENGTH + 1)
        while (match(t, /^[ \t]*,[ \t]*[A-Za-z_][A-Za-z0-9_]*/)) { p = p substr(t, 1, RLENGTH); t = substr(t, RLENGTH + 1) }
        gsub(/[ \t]/, "", p); k = split(p, a, ","); for (i = 1; i <= k; i++) print a[i]
      }
    }
    { o = gsub(/[{(]/, "&", u); c = gsub(/[})]/, "&", u); depth += o - c }'
}

# js_module_added <specifier> <changed code paths>: whether a relative or absolute JS module path
# ("./lib/x", "/work/src/x.js") is a file among the paths: a package name never is.
js_module_added() {
  local m="$1" p q
  case "$m" in .*|/*) ;; *) return 1 ;; esac
  while :; do case "$m" in ./*) m="${m#./}" ;; ../*) m="${m#../}" ;; /*) m="${m#/}" ;; *) break ;; esac; done
  m="${m%.[cm][jt]s}"; m="${m%.[jt]sx}"; m="${m%.[jt]s}"
  while IFS= read -r p; do
    case "$p" in *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.mts|*.cts) ;; *) continue ;; esac
    q="${p%.*}"; q="${q%/index}"
    [ -n "$m" ] && { [ "$q" = "$m" ] || [ "${q%/"$m"}" != "$q" ] || [ "${m%/"$q"}" != "$m" ]; } && return 0
  done <<<"$2"
  return 1
}

# red_needed <ticket type>: whether the type asks for a failing test (not chore, docs, refactor).
red_needed() { case "$1" in chore|docs|refactor) return 1 ;; esac; }

# red_verdict <result> <ticket type>: ok | warn | block, by TP_RED_ON_BASE and the ticket's type.
# A bug needs a failing test. A missing new API alone only demonstrates a dependency.
red_verdict() {
  [ "$RED_ON_BASE" != off ] || { echo ok; return; }
  red_needed "$2" || { echo ok; return; }
  case "$1" in
    red) echo ok; return ;;
    "red (new API)") if [ "$2" != bug ]; then echo ok; return; fi ;;
  esac
  [ "$RED_ON_BASE" = block ] && echo block || echo warn
}

# red_note <result> <ticket type>: the warning for the top of the PR, or nothing.
red_note() {
  case "$2" in chore|docs|refactor) return 0 ;; esac
  [ "$RED_ON_BASE" != off ] || { echo "Red on base was off for this run (TP_RED_ON_BASE=off): check by hand that the changed tests fail without the change."; return 0; }
  local why
  case "$1" in
    red) ;;
    "red (new API)") if [ "$2" = bug ]; then echo "Only a new API was missing on base. Verify the bug with a failing assertion."; fi ;;
    red*) echo "Partial test evidence: $1. Check the untested files." ;;
    none) echo "No test file changed for this $2 ticket: check how the change is tested." ;;
    green) echo "The changed tests also pass on the base commit, without the change: they may not test it." ;;
    *) why="${1#unknown}"; why="${why# (}"; why="${why%)}"
       echo "Red on base was not judged (${why:-no result}): check by hand that the changed tests fail without the change." ;;
  esac
}
