#!/usr/bin/env bash
# Red on base: do the change's tests fail without the change? A test that passes on the base
# commit does not test what the ticket asked for (or the agent wrote a test of nothing). This is
# buildgate's "a new test must fail on base" rule, the one executed check its evals credited.
# Sourced by run.sh, never run.
#
#   TP_RED_ON_BASE=warn (default) | block | off
#     warn: the PR opens with a warning at the top; block: the ticket fails instead.
#     Only feature and bug tickets are judged; a chore may add tests that pass on base.
#   .ticket-to-pr/test-cmd   the command that runs given test files (default by stack, below);
#                            it gets the changed test files as arguments

RED_ON_BASE="${TP_RED_ON_BASE:-warn}"

# changed_tests <work> <base> <tree>: test files the change adds or modifies.
changed_tests() {
  git -C "$1" diff --no-renames --name-only --diff-filter=AM "$2" "$3" | grep -E "$TEST_FILE" || true
}

# go_test_cmd <dir> <red: 0|1> <files...>: go test on the files' packages, run from each file's
# nearest go.mod (a nested module is not a package of the root one). With red=1: -json, and only
# the tests the files define. Fails unless every file is Go and inside a module.
go_test_cmd() {
  local dir="$1" red="$2" f d m rel pairs="" cmd all="" n=0 names pkgs flags; shift 2
  [ "$#" -gt 0 ] || return 1   # no test file: no command (a do-nothing run would read as a pass)
  for f in "$@"; do
    case "$f" in *.go) ;; *) return 1 ;; esac
    m="$(dirname "$f")"
    while [ "$m" != . ] && [ ! -f "$dir/$m/go.mod" ]; do m="$(dirname "$m")"; done
    [ -f "$dir/$m/go.mod" ] || return 1
    pairs="$pairs$m	$f
"
  done
  while IFS= read -r m; do
    pkgs="" names="" flags=""
    while IFS= read -r f; do
      d="$(dirname "$f")"
      if [ "$m" = . ]; then rel="$d"; else rel="${d#"$m"}"; rel="${rel#/}"; fi
      pkgs="$pkgs./${rel:-.}
"
      [ "$red" = 0 ] || names="$names$(grep -oE '^func (Test|Example|Fuzz)[A-Za-z0-9_]*' "$dir/$f" | sed 's/^func //')
"
    done < <(printf '%s' "$pairs" | awk -F'\t' -v m="$m" '$1 == m { print $2 }')
    pkgs="$(printf '%s' "$pkgs" | sort -u | tr '\n' ' ')"
    names="$(printf '%s' "$names" | grep -vx -e '' -e TestMain | sort -u | paste -sd'|' -)"
    # shellcheck disable=SC2016  # quoted for the box's shell
    [ "$red" = 0 ] || flags="-json ${names:+-run '^($names)\$' }"
    cmd="go test -count=1 $flags$pkgs"
    [ "$m" = . ] || cmd="(cd $(printf '%q' "$m") && $cmd)"
    all="$all$cmd || s=1; "; n=$((n + 1))
  done < <(printf '%s' "$pairs" | cut -f1 | sort -u)
  # One module: its command alone. Several: each runs, and the whole fails if any did.
  # shellcheck disable=SC2016  # $s is the box's
  if [ "$n" = 1 ]; then printf '%s' "$cmd"; else printf 's=0; %s(exit $s)' "$all"; fi
}

# test_cmd <dir> <files...>: the command that runs these test files in <dir>, as a shell string.
test_cmd() {
  local dir="$1"; shift
  if [ -f "$dir/.ticket-to-pr/test-cmd" ]; then printf '%s %s' "$(head -1 "$dir/.ticket-to-pr/test-cmd")" "$*"; return; fi
  go_test_cmd "$dir" 0 "$@" && return
  if [ -f "$dir/pyproject.toml" ] || [ -f "$dir/setup.py" ] || ls "$dir"/requirements*.txt >/dev/null 2>&1; then
    printf 'if [ -f uv.lock ]; then uv sync -q --frozen --all-extras --all-groups; else uv venv -q --allow-existing .venv && { uv pip install -q -e ".[dev,test,tests]" || uv pip install -q -e .; }; fi; . .venv/bin/activate; python -c "import pytest" 2>/dev/null || uv pip install -q pytest; python -m pytest -q -p no:cacheprovider %s' "$*"; return
  fi
  if [ -f "$dir/package.json" ]; then printf 'npm ci --ignore-scripts -s && npm test -s -- %s' "$*"; return; fi
  return 1
}

# red_on_base <work> <base> <tree> <run> <net> [docker args...]: prints one line:
#   red            a changed test runs and fails on the base commit (what we want)
#   red (new API)  the tests fail to build or import on base only for names the change adds
#   green          they pass on the base commit: they do not test the change
#   none           the change touches no test file
#   unknown (why)  no test command, or the run failed some other way (a build or environment
#                  error, no test result): not judged; red_note says so on the PR
red_on_base() {
  local work="$1" base="$2" tree="$3" run="$4" net="$5"; shift 5
  local files dir="$run/redbase" f cmd status=0
  files="$(changed_tests "$work" "$base" "$tree")"
  [ -n "$files" ] || { echo none; return; }
  rm -rf "$dir" "$run/redbase-junit.xml"; mkdir -p "$dir"
  git -C "$work" archive "$base" | tar -x -C "$dir"
  while IFS= read -r f; do
    mkdir -p "$dir/$(dirname "$f")"; git -C "$work" show "$tree:$f" > "$dir/$f"
  done <<< "$files"
  # shellcheck disable=SC2086  # one test path per word: the repo's own file names
  if [ -f "$dir/.ticket-to-pr/test-cmd" ] || ! cmd="$(go_test_cmd "$dir" 1 $files)"; then
    cmd="$(test_cmd "$dir" $files)" || { rm -rf "$dir"; echo "unknown (no test command)"; return; }
  fi
  git -C "$dir" init -q && git -C "$dir" add -A && git -C "$dir" -c user.name=tp -c user.email=tp@local commit -qm base
  mkdir -p "$run/redbase-home"
  # pytest, however the command starts it, writes a JUnit report: where a failure reads as a test's.
  # shellcheck disable=SC2016  # expanded in the box
  box "tp-red-$(basename "$run")" "$dir" "$run/redbase-home" "$net" "$GATE_TIMEOUT" "$@" -- \
    bash -c 'mkdir -p .tp-red; export PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} --junitxml=$PWD/.tp-red/junit.xml"; '"$cmd" \
    > "$run/redbase.log" 2>&1 || status=$?
  [ ! -f "$dir/.tp-red/junit.xml" ] || cp "$dir/.tp-red/junit.xml" "$run/redbase-junit.xml"
  rm -rf "$dir"
  if [ "$status" = 0 ]; then echo green; else red_judge "$run/redbase.log" "$run/redbase-junit.xml" "$work" "$base" "$tree"; fi
}

# red_judge <log> <junit> <work> <base> <tree>: what a failed run on base means: red, red (new
# API) or unknown (...).
red_judge() {
  local log="$1" junit="$2" work="$3" base="$4" tree="$5" names n failed="" added="" code
  # Names the base lacks: Go's build errors, Python's import, attribute and name errors.
  names="$( { grep -oE 'undefined: [A-Za-z_][A-Za-z0-9_.]*|has no field or method [A-Za-z_][A-Za-z0-9_]*' "$log" | sed -E 's/.* //; s/.*\.//'
              grep -oE "(has no attribute|cannot import name|NameError: name) '[A-Za-z_][A-Za-z0-9_]*'" "$log" | sed -E "s/.* '//; s/'\$//"
              grep -oE "No module named '[A-Za-z_][A-Za-z0-9_.]*'" "$log" | sed -E "s/.* '//; s/'\$//; s/^/module:/"
            } | sort -u)"
  # A test that ran and failed: go test (text or -json), pytest's report, jest, vitest, mocha.
  if grep -qE '"Action":"fail"[^}]*"Test":"|^[[:space:]]*--- FAIL: |Tests:?[[:space:]]+[0-9]+ failed|[0-9]+ failing' "$log" \
     || { [ -f "$junit" ] && grep -q '<failure' "$junit"; }; then failed=1; fi
  if [ -n "$names" ]; then
    code="$(git -C "$work" diff --no-renames --name-only "$base" "$tree" | grep -vE "$TEST_FILE" || true)"
    # shellcheck disable=SC2086  # one path per word: the repo's own file names
    [ -z "$code" ] || added="$(git -C "$work" diff --no-renames -U0 "$base" "$tree" -- $code | grep -E '^\+' | grep -vE '^\+\+\+ ')"
    # Every missing name must be one the change's code (not its tests) defines.
    while IFS= read -r n; do
      case "$n" in
        module:*) n="$(printf '%s' "${n#module:}" | tr . /)"
                  printf '%s\n' "$code" | grep -qE "(^|/)$n(\.py|/__init__\.py)\$" || { names=""; break; } ;;
        *) grep -qE "^\+.*\b(func|def|class|type|var|const|interface|struct|enum|fn|let|val)[[:space:]]+(\([^)]*\)[[:space:]]*)?${n}\b|^\+[[:space:]]*${n}[[:space:]]*(:?=|[[:space:]]+[A-Za-z*([])" <<<"$added" \
             || { names=""; break; } ;;
      esac
    done <<< "$names"
    [ -z "$names" ] || { echo "red (new API)"; return; }
  fi
  if [ -n "$failed" ]; then echo red; else echo "unknown (no test failed: a build or environment error)"; fi
}

# red_verdict <result> <ticket type>: ok | warn | block, by TP_RED_ON_BASE and the ticket's type.
# unknown is never a block, and ok here: red_note gives it its own line on the PR.
red_verdict() {
  [ "$RED_ON_BASE" != off ] || { echo ok; return; }
  case "$2" in chore|docs|refactor) echo ok; return ;; esac
  case "$1" in red*|unknown*) echo ok ;; *) [ "$RED_ON_BASE" = block ] && echo block || echo warn ;; esac
}

# red_note <result> <ticket type>: the warning for the top of the PR, or nothing.
red_note() {
  [ "$RED_ON_BASE" != off ] || return 0
  case "$2" in chore|docs|refactor) return 0 ;; esac
  local why
  case "$1" in
    red*) ;;
    none) echo "No test file changed for this $2 ticket: check how the change is tested." ;;
    green) echo "The changed tests also pass on the base commit, without the change: they may not test it." ;;
    *) why="${1#unknown}"; why="${why# (}"; why="${why%)}"
       echo "Red on base was not judged (${why:-no result}): check by hand that the changed tests fail without the change." ;;
  esac
}
