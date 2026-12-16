#!/usr/bin/env bash
# The one gate. The agent runs it before it finishes; the ticket workflow runs it
# before opening a PR; CI runs it on every PR. Same list everywhere.
# The ticket and @claude workflows set TICKET_AUTHOR_CHECK=quick for the authoring agent. A repo
# whose full run is slow may read it to test only the packages that changed: the gate job and CI
# still run everything.
# Lint and format judge only what the change adds: issues the base already had are not the
# change's to fix (an agent made to fix them rewrites code nobody asked it to touch).
set -euo pipefail
cd "$(dirname "$0")/.."

COVERAGE_MIN="${COVERAGE_MIN:-0}"   # optional floor on total unit coverage; the real check is that every criterion has a test
# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, lint and format judge the whole repo.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# gofmt_new: changed Go files that are not gofmt -s clean, unless the base had them unclean too.
gofmt_new() {
  local f bad=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -n "$(gofmt -s -l "$f")" ] || continue
    if [ -n "$(at_base "$f" | gofmt -s -l 2>/dev/null)" ]; then echo "not judged: $f was not gofmt -s clean on the base either"
    else bad="$bad$f
"; fi
  done <<< "$(changed '*.go' ':!vendor/')"
  [ -z "$bad" ] || { echo "not gofmt -s clean (gofmt -s -w these):"; printf '%s' "$bad"; return 1; }
}
# base_tree: a copy of the base commit in $tmp/base, made once, through a scratch index (the
# repo's own index is not touched).
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" \
    && mv "$tmp/b" "$tmp/base"
}
# was_red <command...>: the command fails on the base too, so its failure is old, not this
# change's. A clean checkout of the base is the base: no second run.
was_red() {
  [ -n "$base" ] || return 1
  [ "$(git rev-parse HEAD)" != "$base" ] || [ -n "$(git status --porcelain)" ] || return 0
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") >/dev/null 2>&1
}
# judged <command...>: run a whole-repo check; a failure fails the gate only when the base passes it.
judged() {
  local st=0; "$@" || st=$?
  [ "$st" != 0 ] || return 0
  if was_red "$@"; then echo "OLD FAILURE, NOT JUDGED: '$*' fails on the base too. Fix it in its own ticket."; return 0; fi
  [ -z "$base" ] || echo "'$*' passes on the base and fails with this change"; return "$st"
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint and format judge the whole repo, old issues included"

step "go mod tidy (no diff)"
judged go mod tidy -diff

step "gofmt (changed files)"
gofmt_new

step "go vet"
judged go vet ./...

step "golangci-lint (issues new since the base)"
golangci-lint run ${base:+--new-from-rev="$base"} ./...

step "go build"
go build ./...

step "go test -race with coverage"
go test -race -covermode=atomic -coverprofile=coverage.out ./...

step "coverage >= ${COVERAGE_MIN}%"
total="$(go tool cover -func=coverage.out | awk '/^total:/ {sub("%","",$3); print $3}')"
echo "total coverage: ${total}%"
awk -v t="$total" -v m="$COVERAGE_MIN" 'BEGIN { exit !(t >= m) }' \
  || { echo "coverage ${total}% is below ${COVERAGE_MIN}%"; exit 1; }

step "ADVISORY: govulncheck (reports vulnerabilities, never fails the gate)"
# An advisory step never decides the gate, even when it cannot run (no network to vuln.go.dev,
# a proxy refusing it): it says so loudly instead, and the PR body carries the gate log's last lines.
gobin="$(go env GOBIN)"; vst=0
go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
[ "$vst" -ne 0 ] || "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./... || vst=$?
case "$vst" in
  0) ;;
  3) echo "ADVISORY: govulncheck found vulnerabilities (above); the gate goes on. Fix them in their own ticket." ;;
  *) echo "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
esac

# Integration tests, if the repo has them: set INTEGRATION_CMD below, e.g. "make verify".
INTEGRATION_CMD="${INTEGRATION_CMD:-}"
if [ -n "$INTEGRATION_CMD" ] && [ "${SKIP_INTEGRATION:-0}" != 1 ]; then
  step "integration tests ($INTEGRATION_CMD)"
  $INTEGRATION_CMD
fi

echo; echo "ALL CHECKS PASSED"
