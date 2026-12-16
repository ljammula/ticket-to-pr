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
note() { echo "TP-NOTE: $*"; }   # a check skipped or downgraded: the runner copies these lines into the PR's top warning
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
touched() { { [ -z "$base" ] || git diff --name-only "$base" --; git ls-files --others --exclude-standard; } | sort -u; }  # deletions too
is_base() { [ "$(git rev-parse HEAD)" = "$base" ] && [ -z "$(git status --porcelain)" ]; }
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched without
# line numbers ("path:12:3: " and "line 12"), so moved code is not new and a second copy is.
new_issues() {
  awk 'function key(s) { sub(/:[0-9]+(:[0-9]+)?: /, ": ", s); gsub(/line [0-9]+/, "line N", s); return s }
       FILENAME == ARGV[1] { n[key($0)]++; next } { if (n[key($0)]-- > 0) next; print }' "$1" "$2"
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
# red_on_base <output file> <command...>: the command fails on the base too, so its failure is
# old, not this change's; its output on the base goes to <output file>. A clean checkout of the
# base (read before the targets ran) is the base: no second run, the output is this run's ($tmp/now).
red_on_base() {
  local out="$1"; shift
  [ -n "$base" ] || return 1
  if [ "$the_base" = 1 ]; then cp "$tmp/now" "$out"; return 0; fi
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") > "$out" 2>&1
}
# fail_names: the names of the failing tests in a test run's output (TAP, node --test, Jest,
# Vitest, go test, pytest, cargo), without durations or TAP numbers.
fail_names() {
  awk '{ gsub(/\033\[[0-9;]*[A-Za-z]/, ""); sub(/^[ \t]+/, ""); n = "" }
       /^not ok [0-9]+/ && !/# *(TODO|SKIP|todo|skip)/ { n = $0; sub(/^not ok [0-9]+ *-? */, "", n) }
       /^(✖|✕|×|●) / && !/failing tests:$/ { n = substr($0, index($0, " ") + 1) }
       /^--- FAIL: / { n = $3 }
       /^(FAILED|ERROR|FAIL)[ \t]+[^ \t]/ { n = $0; sub(/^[A-Z]+[ \t]+/, "", n); sub(/ - .*/, "", n) }
       /^test .* \.\.\. FAILED$/ { n = $2 }
       n != "" { sub(/[ \t]*\([0-9.]+ ?m?s\)$/, "", n); sub(/[ \t]+[0-9.]+m?s$/, "", n); print n }'
}
# fail_count: the failure count a test run's summary gives (the last one), or nothing.
fail_count() {
  awk '{ gsub(/\033\[[0-9;]*[A-Za-z]/, "") }
       /^[ \t]*(ℹ|#) fail [0-9]+/ { c = $3 }
       match($0, /[0-9]+ (failed|failing)/) { c = substr($0, RSTART, RLENGTH); sub(/ .*/, "", c) }
       END { if (c != "") print c }'
}
# tests_compared <target>: the target was red on the base and no stand-in runs its tests: judge
# the failing tests instead (sets $how to what was judged). New failing names, or a higher failure count, fail the gate; output
# that names neither fails it too, since the gate cannot tell.
tests_compared() {
  local t="$1" now was new cn cw
  now="$(fail_names < "$tmp/now")"; was="$(fail_names < "$tmp/was")"
  cn="$(fail_count < "$tmp/now")"; cw="$(fail_count < "$tmp/was")"
  if [ -n "$now" ]; then
    new="$(new_issues <(printf '%s\n' "$was") <(printf '%s\n' "$now"))"
    if [ -n "$new" ]; then echo "make $t: tests that fail with this change and pass on the base:"; awk '!s[$0]++' <<< "$new"; return 1; fi
  elif [ -z "$cn" ] || [ -z "$cw" ]; then
    echo "make $t is red on the base too, and its output names no failing test and gives no failure count: the gate"
    echo "cannot tell whether this change adds failures. Make the target pass on the default branch, or set MAKE_TARGETS."
    return 1
  fi
  if [ -n "$cn" ] && [ -n "$cw" ] && [ "$cn" -gt "$cw" ]; then echo "make $t: $cn failing tests with this change, $cw on the base"; return 1; fi
  if [ -n "$now" ]; then how="its failing tests were compared with the base's: no new failing test"
  else how="it names no failing test, so only its failure count was compared: $cn, the base's $cw"; fi
}
# Go: the modules the stand-ins judge, as in the kit's go gate: the root module and each one the
# change touches (a nested go.mod is a module of its own that `./...` from the root skips).
mod_of() {  # mod_of <path>: the directory of the module that holds <path>, or nothing
  local d; d="$(dirname "$1")"
  while :; do
    case "/$d/" in */vendor/*|*/testdata/*) ;; *) [ ! -f "$d/go.mod" ] || { echo "$d"; return; } ;; esac
    [ "$d" != . ] || return 0; d="$(dirname "$d")"
  done
}
go_modules() {  # with nothing changed, or no base, every module
  local f
  { [ ! -f go.mod ] || echo .
    if [ -z "$base" ] || [ "$untouched" = 1 ]; then git ls-files -co --exclude-standard -- go.mod '*/go.mod'; else printf '%s\n' "$touched_files"; fi \
      | while IFS= read -r f; do [ -z "$f" ] || mod_of "$f"; done; } | sort -u
}
in_mods() {  # in_mods <command...>: run it in each judged Go module; fails if it fails in any
  local m st=0
  while IFS= read -r m; do [ -z "$m" ] || { echo "-- module $m"; (cd "$m" && "$@") || st=$?; }; done <<< "$(go_modules)"
  return "$st"
}
# gofmt_new: changed Go files that are not gofmt -s clean, unless the base had them unclean too.
gofmt_new() {
  local f bad="" old=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -n "$(gofmt -s -l "$f")" ] || continue
    if [ -n "$(at_base "$f" | gofmt -s -l 2>/dev/null)" ]; then old="$old $f"
    else bad="$bad$f
"; fi
  done <<< "$(changed '*.go' ':!vendor/')"
  [ -z "$old" ] || note "gofmt not judged for files already not gofmt -s clean on the base:$old"
  [ -z "$bad" ] || { echo "not gofmt -s clean (gofmt -s -w these):"; printf '%s' "$bad"; return 1; }
}
# ruff_new: ruff issues in the changed Python files that the base did not have.
ruff_new() {
  local files f fs=() rst=0 new
  files="$(changed '*.py')"
  [ -n "$files" ] || { echo "no Python files changed"; return 0; }
  command -v uvx >/dev/null || { note "no uvx (uv) in the box: ruff did not run and nothing lints this change"; return 0; }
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
# lint_report: with nothing changed, the stand-in lint judges nothing: count the whole repo's issues.
lint_report() {
  local n=0 st=0
  case "$STACK" in
    go) in_mods golangci-lint run --max-issues-per-linter=0 --max-same-issues=0 --output.text.print-issued-lines=false \
          --output.text.colors=false --show-stats=false ./... > "$tmp/report" 2>&1 || st=$?
        n="$(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true)"; n="$n golangci-lint" ;;
    python) command -v uvx >/dev/null || { note "no uvx (uv) in the box: the repo's ruff issues were not counted"; return 0; }
        uvx ruff check --no-fix --quiet --force-exclude --output-format concise . > "$tmp/report" 2>&1 || st=$?
        n="$(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true)"; n="$n ruff" ;;
  esac
  note "nothing changed since the base, so the stand-in lint judged nothing: the repo has $n issue(s) (counted, not judged$([ "$st" -le 1 ] || echo "; the linter exited $st"))"
}
# kind <target>: what the stack's stand-in checks for a target already red on the base.
# A target such as check or verify may hold both, unless another target is the tests.
kind() {
  case "$1" in test*|unit*) echo test ;; lint*|vet|fmt*|format*|style*) echo lint ;;
    *) case " $MAKE_TARGETS " in *" test"*|*" unit"*) echo lint ;; *) echo lint test ;; esac ;; esac
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): every target is judged as it is, old failures included"
# What the change touches, read before the targets run (they may add files): nothing means
# --gate-only on a clean tree, where a stand-in lint has nothing to judge.
touched_files="$(touched)"; untouched=0; [ -z "$base" ] || [ -n "$touched_files" ] || untouched=1
the_base=0; [ -z "$base" ] || ! is_base || the_base=1

if [ "$STACK" = python ] && command -v uv >/dev/null; then
  # The targets' `python`, and the stand-in checks, need an environment: the kit's python gate's.
  step "install (uv venv: the package and its requirements)"
  uv venv -q --allow-existing .venv
  for f in requirements*.txt; do [ -f "$f" ] && uv pip install -q -r "$f"; done
  if [ -f pyproject.toml ] || [ -f setup.py ]; then uv pip install -q -e ".[dev,test,tests]" || uv pip install -q -e .; fi
  # shellcheck disable=SC1091
  . .venv/bin/activate
  python -c 'import pytest' 2>/dev/null || uv pip install -q pytest
elif [ "$STACK" = python ]; then note "no uv in the box: no environment was installed for the targets"
fi

stand_in=""
for t in $MAKE_TARGETS; do
  step "make $t"
  set +e; make "$t" 2>&1 | tee "$tmp/now"; mst="${PIPESTATUS[0]}"; set -e
  [ "$mst" != 0 ] || continue
  if ! red_on_base "$tmp/was" make "$t"; then [ -z "$base" ] || echo "make $t passes on the base and fails with this change"; exit "$mst"; fi
  k="$(kind "$t")"; how="the stack's own check stands in below"
  case " $k " in *" test "*) case "$STACK" in go|python) ;; *) tests_compared "$t" || exit 1 ;; esac ;; esac
  note "OLD FAILURE, NOT JUDGED: make $t fails on the base too; $how. Fix it in its own ticket."
  stand_in="$stand_in $k"
done

case " $stand_in " in *" lint "*)
  if [ "$untouched" = 1 ] && { [ "$STACK" = go ] || [ "$STACK" = python ]; }; then
    step "lint report (stands in for the red lint target; nothing changed since the base: counted, not judged)"; lint_report
  else case "$STACK" in
    go) step "gofmt and golangci-lint (changed code, new issues only; stand in for the red lint target)"
        note "the stack's own lint (gofmt, golangci-lint on new issues) ran instead of the red lint target"
        gofmt_new
        in_mods golangci-lint run ${base:+--new-from-rev="$base"} ./... ;;
    python) step "ruff (issues new in the changed files; stands in for the red lint target)"
        note "the stack's own lint (ruff on new issues in the changed files) ran instead of the red lint target"; ruff_new ;;
    *) step "lint"; note "no stand-in lint for stack '${STACK:-none}': nothing lints this change until the red target passes on the default branch" ;;
  esac; fi ;;
esac
case " $stand_in " in *" test "*)
  case "$STACK" in
    go) step "go test -race ./... (stands in for the red test target)"
        note "go test -race in each judged module ran instead of the red test target"; in_mods go test -race ./... ;;
    python) step "pytest (stands in for the red test target)"; note "pytest ran instead of the red test target"; python -m pytest -q ;;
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
      3) note "ADVISORY: govulncheck found vulnerabilities (in the gate log); the gate goes on. Fix them in their own ticket." ;;
      *) note "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
    esac
    ;;
  python)
    step "ADVISORY: pip-audit (reports vulnerable dependencies, never fails the gate)"
    reqs="$tmp/reqs"
    if [ -f uv.lock ]; then uv export -q --frozen --no-hashes --no-emit-project --format requirements-txt > "$reqs" || true
    else cat requirements*.txt > "$reqs" 2>/dev/null || true; fi
    if [ ! -s "$reqs" ]; then note "ADVISORY NOT RUN: no uv.lock or requirements*.txt for pip-audit: add the repo's own audit to the targets"
    elif ! uvx pip-audit -r "$reqs" --no-deps --disable-pip --progress-spinner off; then
      note "ADVISORY: pip-audit found vulnerabilities or could not run (in the gate log); the gate goes on. Fix them in their own ticket."
    fi
    ;;
  node)
    step "ADVISORY: audit (production dependencies, high and above; reports, never fails the gate)"
    ast=0
    if [ -f pnpm-lock.yaml ]; then pnpm audit --prod --audit-level high || ast=$?
    elif [ -f yarn.lock ]; then yarn npm audit --environment production --severity high || ast=$?
    else npm audit --omit=dev --audit-level=high || ast=$?; fi
    [ "$ast" = 0 ] || note "ADVISORY: the audit found vulnerabilities or could not run (exit $ast, in the gate log); the gate goes on. Fix them in their own ticket."
    ;;
  *) step "dependency audit"; echo "no single stack at the top level: add the repo's own audit to the targets" ;;
esac

echo; echo "ALL CHECKS PASSED"
