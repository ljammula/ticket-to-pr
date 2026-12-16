#!/usr/bin/env bash
# The one gate, for a Python repo. The agent runs it before it finishes; the runner runs it
# before opening a PR. Needs uv (https://docs.astral.sh/uv/). Uses no secrets: tests that need
# keys belong in scripts/check-live.sh, which runs only after review.
# Lint, format and types judge only what the change adds: issues the base already had are not the
# change's to fix (an agent made to fix them rewrites code nobody asked it to touch).
set -euo pipefail
cd "$(dirname "$0")/.."   # point this at the package folder in a monorepo

# The change's base: LINT_BASE (the runner sets HEAD: in its box the change is not committed), else
# where HEAD left the default branch. With no base, lint judges the whole of each changed file.
LINT_BASE="${LINT_BASE:-$(git rev-parse -q --verify origin/HEAD >/dev/null && echo origin/HEAD || echo origin/main)}"
base="$(git merge-base "$LINT_BASE" HEAD 2>/dev/null || true)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

step() { printf '\n== %s\n' "$1"; }
note() { echo "TP-NOTE: $*"; }   # a check skipped or downgraded: the runner copies these lines into the PR's top warning
changed() {  # changed <pathspec>...: files added or changed since the base, tracked or not
  { if [ -n "$base" ]; then git diff --name-only --diff-filter=ACMR "$base" -- "$@"; else git ls-files -- "$@"; fi
    git ls-files --others --exclude-standard -- "$@"; } | sort -u | while IFS= read -r f; do [ -f "$f" ] && echo "$f"; done
}
at_base() { [ -n "$base" ] && git show "$base:$1" 2>/dev/null; }  # at_base <file>: its text at the base
# --no-fix: a repo's `fix = true` must not edit the tree the gate judges.
ruff_check() { uvx ruff check --no-fix --quiet --force-exclude --output-format concise "$@"; }
# new_issues <base issues> <issues now>: the lines now that the base did not have, matched without
# line numbers ("path:12:3: ", and "line 12" as in F811's "from line 12"), so moved code is not new
# and a second copy is.
new_issues() {
  awk 'function key(s) { sub(/:[0-9]+(:[0-9]+)?: /, ": ", s); gsub(/line [0-9]+/, "line N", s); return s }
       FILENAME == ARGV[1] { n[key($0)]++; next } { if (n[key($0)]-- > 0) next; print }' "$1" "$2"
}

# base_tree: a copy of the base commit in $tmp/base, made once, through a scratch index (the
# repo's own index is not touched).
base_tree() {
  [ ! -d "$tmp/base" ] || return 0
  GIT_INDEX_FILE="$tmp/index" git read-tree "$base" && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$tmp/b/" \
    && mv "$tmp/b" "$tmp/base"
}
[ -n "$base" ] || echo "no base revision ($LINT_BASE not found): lint judges every changed file whole, old issues included"
# Nothing changed since the base (--gate-only on a clean tree): lint has nothing to judge. Read
# before the install, which may add files (.venv).
untouched=0
[ -z "$base" ] || [ -n "$( { git diff --name-only "$base" --; git ls-files --others --exclude-standard; } )" ] || untouched=1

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
files="$(changed '*.py')"

step "ruff check (issues new in the changed files)"
if [ "$untouched" = 1 ]; then
  rst=0; ruff_check . > "$tmp/now" 2>&1 || rst=$?; ruff_fmt=0
  uvx ruff format --check --quiet --force-exclude . > "$tmp/fmt" 2>&1 || ruff_fmt="$(grep -c . "$tmp/fmt" || true)"
  note "nothing changed since the base, so lint and format judged nothing: the repo has $(grep -cE '^[^ ]+:[0-9]+(:[0-9]+)?: ' "$tmp/now" || true) ruff issue(s) and $ruff_fmt file(s) not ruff-formatted (counted, not judged$([ "$rst" -le 1 ] || echo "; ruff exited $rst"))"
elif [ -z "$files" ]; then echo "no Python files changed"
else
  fs=(); while IFS= read -r f; do fs+=("$f"); done <<< "$files"
  rst=0; ruff_check "${fs[@]}" > "$tmp/now" || rst=$?
  [ "$rst" -le 1 ] || { cat "$tmp/now"; echo "ruff could not run (exit $rst)"; exit 1; }
  : > "$tmp/was"
  for f in "${fs[@]}"; do at_base "$f" | ruff_check --stdin-filename "$f" - >> "$tmp/was" || true; done
  new="$(new_issues "$tmp/was" "$tmp/now")"
  old=$(( $(wc -l < "$tmp/now") - $(printf '%s' "$new" | grep -c . || true) ))
  [ "$old" -le 0 ] || echo "$old issue(s) the base already had in these files: not judged"
  if [ -n "$new" ]; then echo "new ruff issues:"; echo "$new"; exit 1; fi
  echo "no new issues"
fi

step "ruff format --check (changed files that were formatted before)"
bad=0; old=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  uvx ruff format --check --quiet --force-exclude "$f" >/dev/null 2>&1 && continue
  if at_base "$f" >/dev/null && ! at_base "$f" | uvx ruff format --check --quiet --stdin-filename "$f" - >/dev/null 2>&1; then
    old="$old $f"
  else echo "not ruff-formatted: $f (run: ruff format $f)"; bad=1; fi
done <<< "$files"
[ -z "$old" ] || note "ruff format not judged for files already not ruff-formatted on the base:$old"
[ "$bad" = 0 ] || exit 1

step "mypy (if the repo configures it; errors new since the base)"
cfg=""; for c in mypy.ini pyproject.toml; do grep -qE '^\[(mypy|tool\.mypy)\]' "$c" 2>/dev/null && { cfg="$c"; break; }; done
if [ -n "$cfg" ]; then
  python -c 'import mypy' 2>/dev/null || uv pip install -q mypy
  margs=(); grep -qE '^files *=' "$cfg" || margs=(.)   # config with no files: mypy needs a target
  mst=0; python -m mypy "${margs[@]}" > "$tmp/mypy-now" 2>&1 || mst=$?; cat "$tmp/mypy-now"
  if [ "$mst" != 0 ]; then
    : > "$tmp/mypy-was"; wst=0   # no base to run on: every error counts
    if [ -n "$base" ] && base_tree; then (cd "$tmp/base" && python -m mypy "${margs[@]}") > "$tmp/mypy-was" 2>&1 || wst=$?; fi
    new="$(new_issues "$tmp/mypy-was" "$tmp/mypy-now" | grep ': error:' || true)"
    if [ -n "$new" ]; then echo; echo "new mypy errors:"; echo "$new"; exit 1; fi
    [ "$wst" != 0 ] || { echo "mypy passes on the base and fails with this change"; exit 1; }
    note "OLD FAILURE, NOT JUDGED: mypy fails on the base too; its errors were compared with the base's: none new. Fix them in their own ticket."
  fi
else
  echo "not configured"
fi

step "pytest"
python -m pytest -q

step "ADVISORY: pip-audit (installed dependencies; reports, never fails the gate)"
uv pip freeze --exclude-editable > "$tmp/reqs" 2>/dev/null || true
if [ ! -s "$tmp/reqs" ]; then echo "no third-party packages installed"
elif ! uvx pip-audit -r "$tmp/reqs" --no-deps --disable-pip --progress-spinner off; then
  note "ADVISORY: pip-audit found vulnerabilities or could not run (in the gate log); the gate goes on. Fix them in their own ticket."
fi

echo; echo "ALL CHECKS PASSED"
