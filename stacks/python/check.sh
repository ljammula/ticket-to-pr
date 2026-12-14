#!/usr/bin/env bash
# The one gate, for a Python repo. The agent runs it before it finishes; the runner runs it
# before opening a PR. Needs uv (https://docs.astral.sh/uv/). Uses no secrets: tests that need
# keys belong in scripts/check-live.sh, which runs only after review.
set -euo pipefail
cd "$(dirname "$0")/.."   # point this at the package folder in a monorepo

LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"  # ruff checks only files changed since the default branch
step() { printf '\n== %s\n' "$1"; }

step "install (uv)"
if [ -f uv.lock ]; then
  uv sync --frozen --all-extras --all-groups
else
  uv venv -q --allow-existing .venv
  for f in requirements*.txt; do [ -f "$f" ] && uv pip install -q -r "$f"; done
  if [ -f pyproject.toml ] || [ -f setup.py ]; then uv pip install -q -e ".[dev,test,tests]" || uv pip install -q -e .; fi
fi
# shellcheck disable=SC1091
. .venv/bin/activate
python -c 'import pytest' 2>/dev/null || uv pip install -q pytest

changed() {  # .py files added or changed since LINT_BASE, tracked or not
  { git diff --name-only --diff-filter=ACMR "$(git merge-base "$LINT_BASE" HEAD)" -- '*.py'
    git ls-files --others --exclude-standard -- '*.py'; } | sort -u | while read -r f; do [ -f "$f" ] && echo "$f"; done
}
files="$(changed)"

step "ruff check (changed files)"
if [ -n "$files" ]; then echo "$files" | xargs uvx ruff check; else echo "no Python files changed"; fi

step "ruff format --check (changed files)"
if [ -n "$files" ]; then echo "$files" | xargs uvx ruff format --check; else echo "no Python files changed"; fi

step "mypy (if the repo configures it)"
if [ -f mypy.ini ] || grep -q '^\[tool\.mypy\]' pyproject.toml 2>/dev/null; then
  python -c 'import mypy' 2>/dev/null || uv pip install -q mypy
  python -m mypy
else
  echo "not configured"
fi

step "pytest"
python -m pytest -q

step "pip-audit (installed dependencies)"
reqs="$(mktemp)"; uv pip freeze --exclude-editable > "$reqs"
if [ -s "$reqs" ]; then uvx pip-audit -r "$reqs" --no-deps --disable-pip --progress-spinner off
else echo "no third-party packages installed"; fi
rm -f "$reqs"

echo; echo "ALL CHECKS PASSED"
