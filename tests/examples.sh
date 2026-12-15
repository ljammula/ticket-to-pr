#!/usr/bin/env bash
# Install the kit into a copy of each example repo (examples/<name>/), check what install.sh and
# the runner find against the example's `expect` file, then run the gate it installed.
#
#   bash tests/examples.sh [--no-gate | --box] [<name>...]
#
#   --no-gate  stop after the checks: no toolchain needed beyond git, bash and make
#   --box      run the gate in the runner's container (local/run.sh --gate-only; needs Docker)
#   default    run the gate on this machine (needs the example's toolchain: go, or uv)
#
# An example is a folder with the repo's files and an `expect` file of `key: value` lines:
#   gate: make <targets> | kit <stack>   what scripts/check.sh runs
#   stack: go | python | node | none     the stack install.sh detects
#   docs: <dir>                          where the engineering standards go
#   template: <path> | none              the PR template the runner finds
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself

mode=native
case "${1:-}" in --no-gate) mode=none; shift ;; --box) mode=box; shift ;; esac
names=("$@")
if [ "${#names[@]}" = 0 ]; then
  for d in "$ROOT"/examples/*/; do names+=("$(basename "$d")"); done
fi

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }

for name in "${names[@]}"; do
  ex="$ROOT/examples/$name"
  [ -f "$ex/expect" ] || { fail "$name: no examples/$name/expect"; continue; }
  echo "== $name"
  # The example as a repo with an origin, as the runner sees one.
  repo="$TMP/$name"; origin="$TMP/$name.git"
  mkdir -p "$repo"; cp -R "$ex/." "$repo/"; rm -f "$repo/expect"
  git init -q --bare "$origin"
  git -C "$repo" init -q && git -C "$repo" add -A && git -C "$repo" commit -qm example
  git -C "$repo" remote add origin "$origin" && git -C "$repo" push -q origin main && git -C "$repo" remote set-head origin -a >/dev/null

  out="$("$ROOT/install.sh" --local --review none "$repo" 2>&1)"; st=$?
  check "$name: install.sh succeeds" "$st" 0
  [ "$st" = 0 ] || { printf '%s\n' "$out" | tail -5; continue; }

  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%:*}"; want="${line#*: }"
    case "$key" in
      gate)
        case "$want" in
          make\ *) check "$name: gate runs $want" "make $(sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p' "$repo/scripts/check.sh")" "$want" ;;
          kit\ *)  check "$name: gate is the kit's ${want#kit } gate" \
                     "$(cmp -s "$ROOT/stacks/${want#kit }/check.sh" "$repo/scripts/check.sh" && echo same)" same ;;
          *) fail "$name: expect gate: '$want' is not 'make <targets>' or 'kit <stack>'" ;;
        esac ;;
      stack)
        got="$(printf '%s\n' "$out" | sed -n 's/^stack     \([a-z]*\).*/\1/p')"
        [ "$got" != mixed ] || got=none
        check "$name: stack $want" "$got" "$want" ;;
      docs)
        check "$name: standards in $want/" "$([ -f "$repo/$want/engineering-standards.md" ] && echo yes)" yes ;;
      template)
        got="$(pr_template "$repo" HEAD)"
        check "$name: PR template $want" "${got:-none}" "$want" ;;
      *) fail "$name: unknown key '$key' in expect" ;;
    esac
  done < "$ex/expect"

  # Merge the install, as a person would: then the runner's preflight finds every kit file.
  git -C "$repo" add -A && git -C "$repo" commit -qm "install the kit" && git -C "$repo" push -q origin main
  git -C "$repo" fetch -q origin
  check "$name: preflight finds the kit on origin/main" "$(base_missing "$repo" origin/main)" ""

  case "$mode" in
    native)
      gate="$(cd "$repo" && LINT_BASE=HEAD ./scripts/check.sh 2>&1)"; st=$?
      check "$name: the gate passes" "$st" 0
      [ "$st" = 0 ] || printf '%s\n' "$gate" | tail -20 ;;
    box)
      "$ROOT/local/run.sh" --gate-only "$repo" >/dev/null 2>&1; st=$?
      check "$name: the gate passes in the box" "$st" 0 ;;
  esac
done

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
