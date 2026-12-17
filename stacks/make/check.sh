#!/usr/bin/env bash
# The one gate, for a repo with its own Makefile: it runs the repo's make targets, then the
# dependency audit for the stack. install.sh picked the targets; change MAKE_TARGETS to change them.
# The agent runs it before it finishes; the runner runs it before opening a PR, in a box with no
# keys and no docker: targets that need Docker get their services from .ticket-to-pr/compose.yml,
# and tests that need keys belong in scripts/check-live.sh, which runs only after review.
set -euo pipefail
cd "$(dirname "$0")/.."

MAKE_TARGETS="@TARGETS@"
STACK="@STACK@"   # go, python, node, or empty: which dependency audit runs after the targets

step() { printf '\n== %s\n' "$1"; }

for t in $MAKE_TARGETS; do
  step "make $t"
  make "$t"
done

case "$STACK" in
  go)
    step "govulncheck (advisory: reports vulnerabilities, does not fail the gate)"
    gobin="$(go env GOBIN)"; vst=0
    go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
    [ "$vst" != 0 ] || "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./... || vst=$?
    case "$vst" in
      0) ;;
      3) echo "govulncheck found vulnerabilities (above): advisory, the gate goes on. Fix them in their own ticket." ;;
      *) echo "govulncheck could not run (exit $vst$([ "$vst" != 137 ] || echo ': out of memory, raise .ticket-to-pr/memory')): advisory, the gate goes on." ;;
    esac
    ;;
  python)
    step "pip-audit"
    reqs="$(mktemp)"
    if [ -f uv.lock ]; then uv export -q --frozen --no-hashes --no-emit-project --format requirements-txt > "$reqs"
    else cat requirements*.txt > "$reqs" 2>/dev/null || true; fi
    if [ -s "$reqs" ]; then uvx pip-audit -r "$reqs" --no-deps --disable-pip --progress-spinner off
    else echo "no uv.lock or requirements*.txt to audit: add the repo's own audit to the targets"; fi
    rm -f "$reqs"
    ;;
  node)
    step "audit (production dependencies, high and above)"
    if [ -f pnpm-lock.yaml ]; then pnpm audit --prod --audit-level high
    elif [ -f yarn.lock ]; then yarn npm audit --environment production --severity high
    else npm audit --omit=dev --audit-level=high; fi
    ;;
  *) step "dependency audit"; echo "no single stack at the top level: add the repo's own audit to the targets" ;;
esac

echo; echo "ALL CHECKS PASSED"
