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
# mod_of <path>: the directory of the Go module that holds <path> (nearest go.mod; vendor/ and
# testdata/ hold no modules of their own), or nothing.
mod_of() {
  local d; d="$(dirname "$1")"
  while :; do
    case "/$d/" in */vendor/*|*/testdata/*) ;; *) [ ! -f "$d/go.mod" ] || { echo "$d"; return; } ;; esac
    [ "$d" != . ] || return 0; d="$(dirname "$d")"
  done
}
# go_modules: the modules the gate judges: the root one and each one the change touches. A nested
# go.mod is a module of its own that `./...` from the root skips. With nothing changed, or no
# base, every module.
go_modules() {
  local f
  { [ ! -f go.mod ] || echo .
    if [ -z "$base" ] || [ "$untouched" = 1 ]; then git ls-files -co --exclude-standard -- go.mod '*/go.mod'; else touched; fi \
      | while IFS= read -r f; do mod_of "$f"; done; } | sort -u
}
in_mod() { echo "-- module $1"; }
# pkgs_of <module>: the changed packages of <module>, as ./dir patterns.
pkgs_of() {
  local f
  changed '*.go' ':!vendor/' | while IFS= read -r f; do
    [ "$(mod_of "$f")" = "$1" ] || continue
    f="$(dirname "$f")"; [ "$1" = . ] || f="${f#"$1"/}"; [ "$f" != "$1" ] || f=.
    if [ "$f" = . ]; then echo .; else echo "./$f"; fi
  done | sort -u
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
# base_tree: a copy of the base commit in $tmp/base, made once, through a scratch index (the
# repo's own index is not touched).
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" \
    && mv "$tmp/b" "$tmp/base"
}
# was_red <module> <command...>: the command fails in <module> on the base too, so its failure is
# old, not this change's. A clean checkout of the base is the base: no second run.
was_red() {
  local m="$1"; shift
  [ -n "$base" ] || return 1
  ! is_base || return 0
  base_tree && [ -f "$tmp/base/$m/go.mod" ] || return 1   # a module new with the change was not red
  ! (cd "$tmp/base/$m" && "$@") >/dev/null 2>&1
}
# judged <module> <command...>: a whole-module check; a failure fails the gate only when the base passes it.
judged() {
  local m="$1" st=0; shift
  (cd "$m" && "$@") || st=$?
  [ "$st" != 0 ] || return 0
  if was_red "$m" "$@"; then note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base too. Fix it in its own ticket."; return 0; fi
  [ -z "$base" ] || echo "'$*' in module $m passes on the base and fails with this change"; return "$st"
}
# compared <module> <command...>: a whole-module check that fails the gate when its output has
# lines the base's lacks (line numbers aside), or when only the base passes it.
compared() {
  local m="$1" st=0 wst=0 new; shift
  (cd "$m" && "$@") > "$tmp/now" 2>&1 || st=$?
  cat "$tmp/now"; [ "$st" != 0 ] || return 0
  if [ -n "$base" ] && is_base; then note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base. Fix it in its own ticket."; return 0; fi
  : > "$tmp/was"   # no base, or a module new with the change: every line is new
  if [ -n "$base" ] && base_tree && [ -f "$tmp/base/$m/go.mod" ]; then
    (cd "$tmp/base/$m" && "$@") 2>&1 | sed "s#$tmp/base#$PWD#g" > "$tmp/was" || wst=$?
  fi
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new since the base ('$*' in module $m):"; echo "$new"; return 1; fi
  [ "$wst" != 0 ] || { echo "'$*' in module $m passes on the base and fails with this change"; return 1; }
  note "OLD FAILURE, NOT JUDGED: '$*' in module $m fails on the base too, with nothing new. Fix it in its own ticket."
}
lint_flags=(--max-issues-per-linter=0 --max-same-issues=0 --output.text.print-issued-lines=false --output.text.colors=false --show-stats=false)
# unused_new <module>: code the change left unused anywhere in the packages it touched. Issues on
# lines the change did not edit (a helper whose last caller it removed) escape --new-from-rev.
unused_new() {
  local m="$1" ps=() p
  while IFS= read -r p; do [ -z "$p" ] || ps+=("$p"); done <<< "$(pkgs_of "$m")"
  [ "${#ps[@]}" != 0 ] || return 0
  # shellcheck disable=SC2329  # run through compared
  unused() { local q=(); for p in "$@"; do [ ! -d "$p" ] || q+=("$p"); done   # the base may lack a new package
    [ "${#q[@]}" = 0 ] || golangci-lint run --enable-only=unused --path-mode=abs "${lint_flags[@]}" "${q[@]}"; }
  compared "$m" unused "${ps[@]}"
}
# lint_report: with nothing changed, lint judges nothing: count the whole repo's issues instead.
lint_report() {
  local m n=0 st f
  f="$(git ls-files -- '*.go' ':!vendor/' | while IFS= read -r g; do [ ! -f "$g" ] || gofmt -s -l "$g"; done | grep -c . || true)"
  for m in "${mods[@]}"; do
    st=0; (cd "$m" && golangci-lint run "${lint_flags[@]}" ./...) > "$tmp/report" 2>&1 || st=$?
    if [ "$st" -gt 1 ]; then cat "$tmp/report"; note "golangci-lint could not run in module $m (exit $st): its issues were not counted"; fi
    n=$(( n + $(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/report" || true) ))
  done
  note "nothing changed since the base, so lint and format judged nothing: the repo has $n golangci-lint issue(s) and $f file(s) not gofmt -s clean (counted, not judged)"
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint and format judge the whole repo, old issues included"
# Nothing changed since the base (--gate-only on a clean tree): lint has nothing to judge. Read
# before any step, as steps may add files (coverage.out).
untouched=0; [ -z "$base" ] || [ -n "$(touched)" ] || untouched=1

mods=(); while IFS= read -r m; do [ -z "$m" ] || mods+=("$m"); done <<< "$(go_modules)"
[ "${#mods[@]}" != 0 ] || { echo "no go.mod at the root or near the changed files: nothing to build"; exit 1; }
echo "Go modules judged: ${mods[*]}"
others=""
while IFS= read -r f; do
  m="$(mod_of "$f")"; case " ${mods[*]} $others " in *" $m "*) ;; *) others="$others $m" ;; esac
done <<< "$(git ls-files -co --exclude-standard -- go.mod '*/go.mod')"
[ -z "${others# }" ] || echo "modules the change does not touch, not run:$others"

step "go mod tidy (no diff)"
for m in "${mods[@]}"; do in_mod "$m"; judged "$m" go mod tidy -diff; done

step "go vet (whole modules: findings new since the base)"
for m in "${mods[@]}"; do in_mod "$m"; compared "$m" go vet ./...; done

if [ "$untouched" = 1 ]; then
  step "lint report (nothing changed since the base: counted, not judged)"
  lint_report
else
  step "gofmt (changed files)"
  gofmt_new

  step "golangci-lint (issues new since the base)"
  for m in "${mods[@]}"; do in_mod "$m"; (cd "$m" && golangci-lint run ${base:+--new-from-rev="$base"} ./...); done

  step "unused code in the changed packages (whole packages, new since the base)"
  for m in "${mods[@]}"; do in_mod "$m"; unused_new "$m"; done
fi

step "go build"
for m in "${mods[@]}"; do in_mod "$m"; (cd "$m" && go build ./...); done

step "go test -race with coverage (each module >= ${COVERAGE_MIN}%)"
i=0
for m in "${mods[@]}"; do
  in_mod "$m"; i=$((i + 1))
  cov="$PWD/coverage.out"; [ "$m" = . ] || cov="$tmp/coverage-$i.out"   # the root's stays where it was
  (cd "$m" && go test -race -covermode=atomic -coverprofile="$cov" ./...)
  total="$(cd "$m" && go tool cover -func="$cov" | awk '/^total:/ {sub("%","",$3); print $3}')"
  echo "total coverage in module $m: ${total}%"
  awk -v t="$total" -v m="$COVERAGE_MIN" 'BEGIN { exit !(t >= m) }' \
    || { echo "coverage ${total}% in module $m is below ${COVERAGE_MIN}%"; exit 1; }
done

step "ADVISORY: govulncheck (reports vulnerabilities, never fails the gate)"
# An advisory step never decides the gate, even when it cannot run (no network to vuln.go.dev,
# a proxy refusing it): it says so loudly instead, and the PR body carries the gate log's last lines.
gobin="$(go env GOBIN)"; vst=0
go install golang.org/x/vuln/cmd/govulncheck@v1.11.0 || vst=$?   # pinned: bump on purpose, not by surprise
for m in "${mods[@]}"; do [ "$vst" -ne 0 ] || (cd "$m" && "${gobin:-$(go env GOPATH)/bin}/govulncheck" ./...) || vst=$?; done
case "$vst" in
  0) ;;
  3) note "ADVISORY: govulncheck found vulnerabilities (in the gate log); the gate goes on. Fix them in their own ticket." ;;
  *) note "ADVISORY NOT RUN: govulncheck could not run (exit $vst); the gate goes on without it." ;;
esac

# Integration tests, if the repo has them: set INTEGRATION_CMD below, e.g. "make verify".
INTEGRATION_CMD="${INTEGRATION_CMD:-}"
if [ -n "$INTEGRATION_CMD" ] && [ "${SKIP_INTEGRATION:-0}" != 1 ]; then
  step "integration tests ($INTEGRATION_CMD)"
  $INTEGRATION_CMD
fi

echo; echo "ALL CHECKS PASSED"
