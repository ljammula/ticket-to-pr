#!/usr/bin/env bash
# What a change may not do, checked after the agent and before the gate. Sourced, never run.

# The Actions gate (ticket.yml) fetches this file at its kit-ref and runs guard too: one copy.
# Paths the agent may not change, including the lint and type settings of Python and Node repos.
PROTECTED='^(\.github/|\.claude/|\.ticket-to-pr/|scripts/|backlog/|AGENTS\.md$|CLAUDE\.md$|(GNU)?[Mm]akefile$)|(^|/)(engineering-standards\.md|design-guide/.*|\.golangci\.yml|\.?ruff\.toml|mypy\.ini|\.eslintrc[^/]*|eslint\.config\.[^/]*)$'
TEST_FILE='(_test\.go|(^|/)test_[^/]*\.py|_test\.py|\.(test|spec)\.[cm]?[jt]sx?)$'
DOC_FILES=(':!*.md' ':!*.mdx' ':!*.txt' ':!*.rst')   # not checked for skip markers
SKIP_ADDED='\b[tb]\.Skip|\bT\(\)\.Skip|pytest\.mark\.skip|unittest\.skip|\b(it|test|describe)\.(skip|only)(\(|\.each)|\bx(it|describe)\('

# guard <work> <base> [plan dir]: stage the change and refuse protected paths, deleted or skipped
# tests, or a lost executable bit. The plan dir is staged even where gitignored, and is checked like the rest, but a change
# to it alone is not a change: the build must change code.
guard() {
  local work="$1" base="$2" pdir="${3:-}" changed bad
  git -C "$work" add -A
  [ -z "$pdir" ] || [ ! -d "$work/$pdir" ] || git -C "$work" add -f -- "$pdir"
  changed="$(git -C "$work" diff --cached --name-only "$base")"
  [ -n "$(printf '%s\n' "$changed" | grep -v -e '^$' ${pdir:+-e "^$pdir/"} || true)" ] \
    || { say "the agent made no change${pdir:+ outside the plan}"; return 1; }
  bad="$(printf '%s\n' "$changed" | grep -E "$PROTECTED" || true)"
  [ -z "$bad" ] || { say "the agent changed protected paths: $bad"; return 1; }
  bad="$(git -C "$work" diff --cached --name-only --diff-filter=D "$base" | grep -E "$TEST_FILE" || true)"
  [ -z "$bad" ] || { say "the agent deleted tests: $bad"; return 1; }
  bad="$(git -C "$work" diff --cached --raw --no-renames "$base" | awk -F'\t' '$1 ~ /^:100755 100644 / {print $2}' | paste -sd' ' -)"
  [ -z "$bad" ] || { say "the agent dropped the executable bit: $bad"; return 1; }
  # Code only: a plan or a doc may quote the rule ("no t.Skip") without skipping anything.
  local added; added="$(git -C "$work" diff --cached -U0 "$base" -- . "${DOC_FILES[@]}" | grep -E '^\+' || true)"
  if grep -qE "$SKIP_ADDED" <<<"$added"; then
    say "the agent added a skipped or focused test"; return 1
  fi
}
