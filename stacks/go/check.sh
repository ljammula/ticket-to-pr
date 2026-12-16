#!/usr/bin/env bash
# The one gate. The agent runs it before it finishes; the ticket workflow runs it
# before opening a PR; CI runs it on every PR. Same list everywhere.
# The ticket and @claude workflows set TICKET_AUTHOR_CHECK=quick for the authoring agent. A repo
# whose full run is slow may read it to test only the packages that changed: the gate job and CI
# still run everything.
set -euo pipefail
cd "$(dirname "$0")/.."

COVERAGE_MIN="${COVERAGE_MIN:-0}"   # optional floor on total unit coverage; the real check is that every criterion has a test
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"  # lint reports only issues new since the default branch: the existing code predates the linter

step() { printf '\n== %s\n' "$1"; }

step "go mod tidy (no diff)"
go mod tidy -diff

step "gofmt"
unformatted="$(gofmt -s -l . | grep -v '^vendor/' || true)"
if [ -n "$unformatted" ]; then
  echo "not gofmt -s clean:"; echo "$unformatted"; exit 1
fi

step "go vet"
go vet ./...

step "golangci-lint"
golangci-lint run --new-from-merge-base="$LINT_BASE" ./...

step "go build"
go build ./...

step "go test -race with coverage"
go test -race -covermode=atomic -coverprofile=coverage.out ./...

step "coverage >= ${COVERAGE_MIN}%"
total="$(go tool cover -func=coverage.out | awk '/^total:/ {sub("%","",$3); print $3}')"
echo "total coverage: ${total}%"
awk -v t="$total" -v m="$COVERAGE_MIN" 'BEGIN { exit !(t >= m) }' \
  || { echo "coverage ${total}% is below ${COVERAGE_MIN}%"; exit 1; }

step "govulncheck (advisory: reports vulnerabilities, does not fail the gate)"
# An advisory step never decides the gate, even when it cannot run (no network to vuln.go.dev,
# a proxy refusing it): it says so loudly instead, and the PR body carries the gate log's last lines.
gobin="$(go env GOBIN)"; vst=0
go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
[ "$vst" -ne 0 ] || "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./... || vst=$?
case "$vst" in
  0) ;;
  3) echo "govulncheck found vulnerabilities (above): advisory, the gate goes on. Fix them in their own ticket." ;;
  *) echo "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
esac

# Integration tests, if the repo has them: set INTEGRATION_CMD below, e.g. "make verify".
INTEGRATION_CMD="${INTEGRATION_CMD:-}"
if [ -n "$INTEGRATION_CMD" ] && [ "${SKIP_INTEGRATION:-0}" != 1 ]; then
  step "integration tests ($INTEGRATION_CMD)"
  $INTEGRATION_CMD
fi

echo; echo "ALL CHECKS PASSED"
