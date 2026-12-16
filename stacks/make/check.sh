#!/usr/bin/env bash
# The one gate, for a repo with its own Makefile: it runs the repo's make targets, then the
# dependency audit for the stack. install.sh picked the targets; change MAKE_TARGETS to change them.
# The agent runs it before it finishes; the runner runs it before opening a PR, in a box with no
# keys and no docker: targets that need Docker get their services from .ticket-to-pr/compose.yml,
# and tests that need keys belong in scripts/check-live.sh, which runs only after review.
# A target that already fails on the base (old lint debt, a toolchain newer than the repo's) is
# not the change's to fix: it is reported, not judged, and the stack's own check for what that
# target covers runs instead, judging only what the change adds.
set -euo pipefail
cd "$(dirname "$0")/.."

MAKE_TARGETS="@TARGETS@"
STACK="@STACK@"   # go, python, node, or empty: which dependency audit runs after the targets

# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, every target is judged as it is.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched on
# "path: rule message" without line numbers, so moved code is not new and a second copy is.
new_issues() {
  awk 'FILENAME == ARGV[1] { sub(/:[0-9]+(:[0-9]+)?: /, ": "); n[$0]++; next }
       { k = $0; sub(/:[0-9]+(:[0-9]+)?: /, ": ", k); if (n[k]-- > 0) next; print }' "$1" "$2"
}
# base_tree: a copy of the base commit in $tmp/base (node_modules and .venv linked in), made once,
# through a scratch index (the repo's own index is not touched).
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" \
    || return 1
  for d in node_modules .venv; do [ ! -d "$d" ] || ln -s "$PWD/$d" "$tmp/b/$d"; done
  mv "$tmp/b" "$tmp/base"
}
# was_red <command...>: the command fails on the base too, so its failure is old, not this
# change's. A clean checkout of the base is the base: no second run.
was_red() {
  [ -n "$base" ] || return 1
  [ "$(git rev-parse HEAD)" != "$base" ] || [ -n "$(git status --porcelain)" ] || return 0
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") >/dev/null 2>&1
}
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
# ruff_new: ruff issues in the changed Python files that the base did not have.
ruff_new() {
  local files f fs=() rst=0 new
  files="$(changed '*.py')"
  [ -n "$files" ] || { echo "no Python files changed"; return 0; }
  command -v uvx >/dev/null || { echo "no uvx (uv): ruff cannot run, nothing stands in"; return 0; }
  while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  # --no-fix: a repo's `fix = true` must not edit the tree the gate judges.
  uvx ruff check --no-fix --quiet --force-exclude --output-format concise "${fs[@]}" > "$tmp/now" || rst=$?
  [ "$rst" -le 1 ] || { cat "$tmp/now"; echo "ruff could not run (exit $rst)"; return 1; }
  : > "$tmp/was"
  for f in "${fs[@]}"; do
    at_base "$f" | uvx ruff check --no-fix --quiet --force-exclude --output-format concise --stdin-filename "$f" - >> "$tmp/was" || true
  done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new ruff issues:"; echo "$new"; return 1; fi
  echo "no new ruff issues in the changed files"
}
# kind <target>: what the stack's stand-in checks for a target already red on the base.
# A target such as check or verify may hold both, unless another target is the tests.
kind() {
  case "$1" in test*|unit*) echo test ;; lint*|vet|fmt*|format*|style*) echo lint ;;
    *) case " $MAKE_TARGETS " in *" test"*|*" unit"*) echo lint ;; *) echo lint test ;; esac ;; esac
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): every target is judged as it is, old failures included"

if [ "$STACK" = python ] && command -v uv >/dev/null; then
  # The targets' `python`, and the stand-in checks, need an environment: the kit's python gate's.
  step "install (uv venv: the package and its requirements)"
  uv venv -q --allow-existing .venv
  for f in requirements*.txt; do [ -f "$f" ] && uv pip install -q -r "$f"; done
  if [ -f pyproject.toml ] || [ -f setup.py ]; then uv pip install -q -e ".[dev,test,tests]" || uv pip install -q -e .; fi
  # shellcheck disable=SC1091
  . .venv/bin/activate
  python -c 'import pytest' 2>/dev/null || uv pip install -q pytest
fi

stand_in=""
for t in $MAKE_TARGETS; do
  step "make $t"
  mst=0; make "$t" || mst=$?
  [ "$mst" != 0 ] || continue
  if ! was_red make "$t"; then [ -z "$base" ] || echo "make $t passes on the base and fails with this change"; exit "$mst"; fi
  echo "OLD FAILURE, NOT JUDGED: make $t fails on the base too. Fix it in its own ticket; the stack's own check stands in below."
  stand_in="$stand_in $(kind "$t")"
done

case " $stand_in " in *" lint "*)
  case "$STACK" in
    go) step "gofmt and golangci-lint (changed code, new issues only; stand in for the red lint target)"
        gofmt_new
        golangci-lint run ${base:+--new-from-rev="$base"} ./... ;;
    python) step "ruff (issues new in the changed files; stands in for the red lint target)"; ruff_new ;;
    *) step "lint"; echo "no stand-in lint for stack '${STACK:-none}': nothing lints this change until the target passes on the default branch" ;;
  esac ;;
esac
case " $stand_in " in *" test "*)
  case "$STACK" in
    go) step "go test -race ./... (stands in for the red test target)"; go test -race ./... ;;
    python) step "pytest (stands in for the red test target)"; python -m pytest -q ;;
    *) step "tests"; echo "no stand-in tests for stack '${STACK:-none}': the red target's tests do not run until it passes on the default branch" ;;
  esac ;;
esac

# Dependency audits are advisory: they report, never fail the gate, even when they cannot run.
case "$STACK" in
  go)
    step "ADVISORY: govulncheck (reports vulnerabilities, never fails the gate)"
    gobin="$(go env GOBIN)"; vst=0
    go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
    [ "$vst" -ne 0 ] || "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./... || vst=$?
    case "$vst" in
      0) ;;
      3) echo "ADVISORY: govulncheck found vulnerabilities (above); the gate goes on. Fix them in their own ticket." ;;
      *) echo "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
    esac
    ;;
  python)
    step "ADVISORY: pip-audit (reports vulnerable dependencies, never fails the gate)"
    reqs="$tmp/reqs"
    if [ -f uv.lock ]; then uv export -q --frozen --no-hashes --no-emit-project --format requirements-txt > "$reqs" || true
    else cat requirements*.txt > "$reqs" 2>/dev/null || true; fi
    if [ ! -s "$reqs" ]; then echo "no uv.lock or requirements*.txt to audit: add the repo's own audit to the targets"
    elif ! uvx pip-audit -r "$reqs" --no-deps --disable-pip --progress-spinner off; then
      echo "ADVISORY: pip-audit found vulnerabilities or could not run (above); the gate goes on. Fix them in their own ticket."
    fi
    ;;
  node)
    step "ADVISORY: audit (production dependencies, high and above; reports, never fails the gate)"
    ast=0
    if [ -f pnpm-lock.yaml ]; then pnpm audit --prod --audit-level high || ast=$?
    elif [ -f yarn.lock ]; then yarn npm audit --environment production --severity high || ast=$?
    else npm audit --omit=dev --audit-level=high || ast=$?; fi
    [ "$ast" = 0 ] || echo "ADVISORY: the audit found vulnerabilities or could not run (exit $ast, above); the gate goes on. Fix them in their own ticket."
    ;;
  *) step "dependency audit"; echo "no single stack at the top level: add the repo's own audit to the targets" ;;
esac

echo; echo "ALL CHECKS PASSED"
