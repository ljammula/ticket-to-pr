#!/usr/bin/env bash
# The one gate, for a Node repo (JavaScript or TypeScript). The agent runs it before it finishes;
# the runner runs it before opening a PR. Uses the repo's own package.json scripts. Uses no
# secrets: tests that need keys belong in scripts/check-live.sh, which runs only after review.
set -euo pipefail
cd "$(dirname "$0")/.."   # point this at the package folder in a monorepo

step() { printf '\n== %s\n' "$1"; }
has_script() { node -e "process.exit((require('./package.json').scripts||{})[process.argv[1]] ? 0 : 1)" "$1"; }

if [ -f pnpm-lock.yaml ]; then pm=pnpm; install=(pnpm install --frozen-lockfile)
elif [ -f yarn.lock ]; then pm=yarn; install=(yarn install --immutable)
elif [ -f package-lock.json ]; then pm=npm; install=(npm ci)
else pm=npm; install=(npm install --no-audit --no-fund)
fi

step "install ($pm)"
"${install[@]}"

step "lint"
if has_script lint; then $pm run lint; else echo "no lint script"; fi

step "typecheck"
if has_script typecheck; then $pm run typecheck
elif [ -f tsconfig.json ] && [ -x node_modules/.bin/tsc ]; then node_modules/.bin/tsc --noEmit
else echo "no typecheck script or tsconfig.json"; fi

step "build"
if has_script build; then $pm run build; else echo "no build script"; fi

step "test"
has_script test || { echo "package.json has no test script"; exit 1; }
$pm test

step "audit (production dependencies, high and above)"
case "$pm" in
  npm) npm audit --omit=dev --audit-level=high ;;
  pnpm) pnpm audit --prod --audit-level high ;;
  yarn) yarn npm audit --environment production --severity high ;;
esac

echo; echo "ALL CHECKS PASSED"
