#!/usr/bin/env bash
# Red on base: do the change's tests fail without the change? A test that passes on the base
# commit does not test what the ticket asked for (or the agent wrote a test of nothing). This is
# buildgate's "a new test must fail on base" rule, the one executed check its evals credited.
# Sourced by run.sh, never run.
#
#   TP_RED_ON_BASE=warn (default) | block | off
#     warn: the PR opens with a warning at the top; block: the ticket fails instead.
#     Only feature and bug tickets are judged; a chore may add tests that pass on base.
#   .ticket-to-pr/test-cmd   the command that runs given test files (default by stack, below);
#                            it gets the changed test files as arguments

RED_ON_BASE="${TP_RED_ON_BASE:-warn}"

# changed_tests <work> <base> <tree>: test files the change adds or modifies.
changed_tests() {
  git -C "$1" diff --name-only --diff-filter=AM "$2" "$3" | grep -E "$TEST_FILE" || true
}

# test_cmd <dir> <files...>: the command that runs these test files in <dir>, as a shell string.
test_cmd() {
  local dir="$1"; shift
  if [ -f "$dir/.ticket-to-pr/test-cmd" ]; then printf '%s %s' "$(head -1 "$dir/.ticket-to-pr/test-cmd")" "$*"; return; fi
  if [ -f "$dir/go.mod" ]; then
    local pkgs; pkgs="$(for f in "$@"; do printf './%s\n' "$(dirname "$f")"; done | sort -u | tr '\n' ' ')"
    printf 'go test -count=1 %s' "$pkgs"; return
  fi
  if [ -f "$dir/pyproject.toml" ] || [ -f "$dir/setup.py" ] || ls "$dir"/requirements*.txt >/dev/null 2>&1; then
    printf 'if [ -f uv.lock ]; then uv sync -q --frozen --all-extras --all-groups; else uv venv -q --allow-existing .venv && { uv pip install -q -e ".[dev,test,tests]" || uv pip install -q -e .; }; fi; . .venv/bin/activate; python -c "import pytest" 2>/dev/null || uv pip install -q pytest; python -m pytest -q -p no:cacheprovider %s' "$*"; return
  fi
  if [ -f "$dir/package.json" ]; then printf 'npm ci --ignore-scripts -s && npm test -s -- %s' "$*"; return; fi
  return 1
}

# red_on_base <work> <base> <tree> <run> <net> [docker args...]: prints one line:
#   red        the changed tests fail on the base commit (what we want)
#   green      they pass on the base commit: they do not test the change
#   none       the change touches no test file
#   unknown    no test command for this repo
red_on_base() {
  local work="$1" base="$2" tree="$3" run="$4" net="$5"; shift 5
  local files dir="$run/redbase" f cmd
  files="$(changed_tests "$work" "$base" "$tree")"
  [ -n "$files" ] || { echo none; return; }
  rm -rf "$dir"; mkdir -p "$dir"
  git -C "$work" archive "$base" | tar -x -C "$dir"
  while IFS= read -r f; do
    mkdir -p "$dir/$(dirname "$f")"; git -C "$work" show "$tree:$f" > "$dir/$f"
  done <<< "$files"
  # shellcheck disable=SC2086  # one test path per word: the repo's own file names
  cmd="$(test_cmd "$dir" $files)" || { echo unknown; return; }
  git -C "$dir" init -q && git -C "$dir" add -A && git -C "$dir" -c user.name=tp -c user.email=tp@local commit -qm base
  mkdir -p "$run/redbase-home"
  if box "tp-red-$(basename "$run")" "$dir" "$run/redbase-home" "$net" "$GATE_TIMEOUT" "$@" -- \
       bash -c "$cmd" > "$run/redbase.log" 2>&1; then echo green; else echo red; fi
  rm -rf "$dir"
}

# red_verdict <result> <ticket type>: ok | warn | block, by TP_RED_ON_BASE and the ticket's type.
red_verdict() {
  [ "$RED_ON_BASE" != off ] || { echo ok; return; }
  case "$2" in chore|docs|refactor) echo ok; return ;; esac
  case "$1" in red|unknown) echo ok ;; *) [ "$RED_ON_BASE" = block ] && echo block || echo warn ;; esac
}
