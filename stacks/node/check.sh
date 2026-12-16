#!/usr/bin/env bash
# The one gate, for a Node repo (JavaScript or TypeScript). The agent runs it before it finishes;
# the runner runs it before opening a PR. Uses the repo's own package.json scripts. Uses no
# secrets: tests that need keys belong in scripts/check-live.sh, which runs only after review.
# Lint and types judge only what the change adds: issues the base already had are not the
# change's to fix (an agent made to fix them rewrites code nobody asked it to touch).
set -euo pipefail
cd "$(dirname "$0")/.."   # point this at the package folder in a monorepo

# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, lint judges the whole repo.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
has_script() { node -e "process.exit((require('./package.json').scripts||{})[process.argv[1]] ? 0 : 1)" "$1"; }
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
# base_tree: a copy of the base commit in $tmp/base (node_modules linked in), made once, through a
# scratch index (the repo's own index is not touched).
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" \
    && { [ ! -d node_modules ] || ln -s "$PWD/node_modules" "$tmp/b/node_modules"; } && mv "$tmp/b" "$tmp/base"
}
# was_red <command...>: the command fails on the base too, so its failure is old, not this
# change's. A clean checkout of the base is the base: no second run.
was_red() {
  [ -n "$base" ] || return 1
  [ "$(git rev-parse HEAD)" != "$base" ] || [ -n "$(git status --porcelain)" ] || return 0
  base_tree || return 1
  ! (cd "$tmp/base" && "$@") >/dev/null 2>&1
}
# eslint_new: ESLint errors in the changed files that the base did not have. 0 when there are none.
eslint_lines() {  # ESLint's JSON on stdin as "path:line:col: rule message", errors only
  node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const r of JSON.parse(s||"[]"))for(const m of r.messages)
    if(m.severity===2)console.log(require("path").relative(process.cwd(),r.filePath)+":"+(m.line||0)+":"+(m.column||0)+": "+(m.ruleId||"error")+" "+m.message)})'
}
eslint_new() {
  local files f fs=() est=0 new
  files="$(changed '*.js' '*.jsx' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.mts' '*.cts')"
  [ -n "$files" ] || { echo "no JavaScript or TypeScript files changed"; return 0; }
  while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  node_modules/.bin/eslint --format json "${fs[@]}" > "$tmp/now.json" || est=$?
  [ "$est" -le 1 ] || { cat "$tmp/now.json"; echo "eslint could not run (exit $est)"; return 1; }
  eslint_lines < "$tmp/now.json" > "$tmp/now"; : > "$tmp/was"
  for f in "${fs[@]}"; do
    at_base "$f" | node_modules/.bin/eslint --format json --stdin --stdin-filename "$f" 2>/dev/null | eslint_lines >> "$tmp/was" || true
  done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  if [ -n "$new" ]; then echo "new ESLint errors:"; echo "$new"; return 1; fi
  echo "no new ESLint errors in the changed files"
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint judges the whole repo, old issues included"

if [ -f pnpm-lock.yaml ]; then pm=pnpm; install=(pnpm install --frozen-lockfile)
elif [ -f yarn.lock ]; then pm=yarn; install=(yarn install --immutable)
elif [ -f package-lock.json ]; then pm=npm; install=(npm ci)
else pm=npm; install=(npm install --no-audit --no-fund)
fi

step "install ($pm)"
"${install[@]}"

step "lint (the repo's script; a failure counts only if the base passes it)"
if ! has_script lint; then echo "no lint script"
elif ! $pm run lint; then
  was_red "$pm" run lint || { [ -z "$base" ] || echo "the lint script passes on the base and fails with this change"; exit 1; }
  echo "OLD FAILURE, NOT JUDGED: the lint script fails on the base too. Fix it in its own ticket."
  if [ -x node_modules/.bin/eslint ]; then step "eslint (errors new in the changed files: stands in for the lint script)"; eslint_new
  else echo "no node_modules/.bin/eslint: nothing stands in for the lint script"; fi
fi

step "typecheck (a failure counts only if the base passes it)"
tc=()
if has_script typecheck; then tc=("$pm" run typecheck)
elif [ -f tsconfig.json ] && [ -x node_modules/.bin/tsc ]; then tc=(node_modules/.bin/tsc --noEmit); fi
if [ "${#tc[@]}" = 0 ]; then echo "no typecheck script or tsconfig.json"
elif ! "${tc[@]}"; then
  was_red "${tc[@]}" || { [ -z "$base" ] || echo "typecheck passes on the base and fails with this change"; exit 1; }
  echo "OLD FAILURE, NOT JUDGED: typecheck fails on the base too. Fix it in its own ticket."
fi

step "build"
if has_script build; then $pm run build; else echo "no build script"; fi

step "test"
has_script test || { echo "package.json has no test script"; exit 1; }
$pm test

step "ADVISORY: audit (production dependencies, high and above; reports, never fails the gate)"
ast=0
case "$pm" in
  npm) npm audit --omit=dev --audit-level=high || ast=$? ;;
  pnpm) pnpm audit --prod --audit-level high || ast=$? ;;
  yarn) yarn npm audit --environment production --severity high || ast=$? ;;
esac
[ "$ast" = 0 ] || echo "ADVISORY: the audit found vulnerabilities or could not run (exit $ast, above); the gate goes on. Fix them in their own ticket."

echo; echo "ALL CHECKS PASSED"
