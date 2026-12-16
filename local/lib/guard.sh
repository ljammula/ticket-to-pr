#!/usr/bin/env bash
# What a change may not do, checked after the agent and before the gate. Sourced, never run.

# Paths the agent may not change. Same list as the Actions workflow, plus the local runner's
# config and the lint and type settings of Python and Node repos.
PROTECTED='^(\.github/|\.claude/|\.ticket-to-pr/|scripts/|backlog/|AGENTS\.md$|CLAUDE\.md$|(GNU)?[Mm]akefile$)|(^|/)(engineering-standards\.md|design-guide/.*|\.golangci\.yml|\.?ruff\.toml|mypy\.ini|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'
# Git's own settings, refused here only: an attribute can hide a file's diff or mark it generated,
# a submodule can swap in other code.
GIT_META='(^|/)\.gitattributes$|^\.gitmodules$'
TEST_FILE='(_test\.go|(^|/)test_[^/]*\.py|_test\.py|\.(test|spec)\.[cm]?[jt]sx?|(^|/)__tests__/[^/]*\.[cm]?[jt]sx?|(Test|Tests|IT|TestCase)\.(java|kt)|(^|/)src/test/.*\.(java|kt|scala|groovy))$'
DOC_FILES=(':!*.md' ':!*.mdx' ':!*.txt' ':!*.rst')   # not checked for skip markers
# Skipped, focused, expected-to-fail or pending tests in Go, Python, JS and JUnit. Jasmine's
# fit/xit need a quoted name next, so model.fit( and def fit( are not tests.
SKIP_ADDED='\bt\.Skip|pytest\.(mark\.(skip|xfail)|skip\(|xfail\(|importorskip\()|unittest\.(skip|expectedFailure)|@expectedFailure|\.skipTest\(|\b(it|test|describe|context|suite)(\.concurrent)?\.(skip|only|todo)\b|@(Disabled[A-Za-z]*|Ignore)\b|(^|[^.[:alnum:]_])[xf](it|test|describe|context)\([[:space:]]*'"['\"\`]"
# Test-runner settings that drop tests from the run, in the files that hold them.
TEST_SELECT='collect_ignore|pytest_ignore_collect|addopts|norecursedirs|testpaths|python_(files|classes|functions)|--deselect|--ignore(-glob)?[= ]|test(PathIgnorePatterns|Match|Regex)'
TEST_SELECT_FILES=('*conftest.py' '*pyproject.toml' '*setup.cfg' '*pytest.ini' '*tox.ini' '*jest.config.*' '*vitest.config.*' '*package.json')
# Test-runner config: edits are often fine (a fixture), so they are named on the PR, not refused.
TEST_CONFIG='(^|/)(conftest\.py|pytest\.ini|tox\.ini|\.coveragerc|noxfile\.py|(jest|vitest|karma|playwright)\.conf(ig)?\.[^/]*|\.mocharc[^/]*|phpunit\.xml(\.dist)?)$'
ASSERTION='\bassert|\bexpect\(|\bt\.(Error|Errorf|Fatal|Fatalf|Fail|FailNow)\b|\brequire\.|\.(toBe|toEqual|should)\b|\bverify\('
GO_BUILD_TAG='^\+[[:space:]]*//[[:space:]]*(go:build|\+build)'

# guard <work> <base> [plan dir]: stage the change and refuse protected paths, tests deleted or
# renamed away, skipped tests, runner settings that drop tests, and symlinks. The plan dir is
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
  bad="$(git -C "$work" diff --cached --no-renames --name-only --diff-filter=D "$base" | grep -E "$TEST_FILE" || true)"
  [ -z "$bad" ] || { say "the agent deleted or renamed tests: $bad"; return 1; }
  bad="$(git -C "$work" diff --cached --no-renames --raw "$base" | awk '$2 == "120000" { sub(/^[^\t]*\t/, ""); print }')"
  [ -z "$bad" ] || { say "the agent added symlinks: $bad"; return 1; }
  # A build constraint added to an existing Go test file takes it out of the gate's run.
  if git -C "$work" diff --cached --no-renames -U0 --diff-filter=M "$base" -- '*_test.go' | grep -qE "$GO_BUILD_TAG"; then
    say "the agent added a build constraint to a test file"; return 1
  fi
  if git -C "$work" diff --cached --no-renames -U0 "$base" -- "${TEST_SELECT_FILES[@]}" | grep -E '^\+' | grep -qE "$TEST_SELECT"; then
    say "the agent changed which tests the runner collects (addopts, collect_ignore, testpaths...)"; return 1
  fi
  # Code only: a plan or a doc may quote the rule ("no t.Skip") without skipping anything.
  local added; added="$(git -C "$work" diff --cached --no-renames -U0 "$base" -- . "${DOC_FILES[@]}" | grep -E '^\+' || true)"
  if grep -qE "$SKIP_ADDED" <<<"$added"; then
    say "the agent added a skipped or focused test"; return 1
  fi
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
  # Assertions taken out of tests that were there before; a line moved within the file is kept.
  while IFS= read -r f; do
    d="$(git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f")"
    n="$(awk 'FILENAME == ARGV[1] { kept[$0]++; next } { if (kept[$0] > 0) kept[$0]--; else c++ } END { print c + 0 }' \
      <(diff_lines + <<<"$d") <(diff_lines - <<<"$d" | grep -E "$ASSERTION"))"
    [ "$n" = 0 ] || echo "$f: $n assertion line(s) removed or changed in an existing test"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "M" { print $2 }' | grep -E "$TEST_FILE")
  while IFS= read -r f; do echo "$f: test-runner config changed"; done \
    < <(printf '%s\n' "$names" | cut -f2- | grep -E "$TEST_CONFIG")
  # A new Go test file behind a build tag does not run in a plain go test.
  while IFS= read -r f; do
    git -C "$work" diff --no-renames -U0 "${range[@]}" -- "$f" | grep -qE "$GO_BUILD_TAG" \
      && echo "$f: new test file has a build constraint: the gate may not run it"
  done < <(printf '%s\n' "$names" | awk -F'\t' '$1 == "A" { print $2 }' | grep -E '_test\.go$')
  lock_warnings "$(printf '%s\n' "$names" | cut -f2-)" "$work" "${tree:-$base}"
  return 0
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
