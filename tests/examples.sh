#!/usr/bin/env bash
# shellcheck extended-analysis=false  # these tests source the whole runner; the full analysis needs over 3 GB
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
#   template: <path> | none              the PR template the runner finds (and fills, keeping every line)
#   lessons: <files>                     optional list of lesson files to preserve
# Natively, each example also gets old lint debt committed on its base: a change that touches the
# indebted file must pass, and one that adds an issue of its own must fail.
set -uo pipefail
# The agent's session sets these; the gates under test must see them only where a test sets them.
unset TP_CHECK_QUIET TICKET_AUTHOR_CHECK LINT_BASE

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=tests/gitattr.sh
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43: tests skipped by name and counted
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself
old_git_pass

mode=native
case "${1:-}" in --no-gate) mode=none; shift ;; --box) mode=box; shift ;; esac
names=("$@")
if [ "${#names[@]}" = 0 ]; then
  for d in "$ROOT"/examples/*/; do names+=("$(basename "$d")"); done
fi

# debt <name> <repo> <stack>: commit old lint debt on the base, then judge two changes to it.
debt() {
  local name="$1" repo="$2" f old good bad out st
  case "$3" in
    python) f=src/greet/__init__.py; old='import os\n'; good='\n\ndef extra() -> int:\n    return 1\n'; bad='import sys\n' ;;
    go) f=greet/debt.go; old='package greet\nfunc  debt() int { return 1 }\n'; good='\nfunc Extra() int { return 2 }\n'; bad='\nfunc unusedNew() int { return 3 }\n' ;;
    *) return 0 ;;
  esac
  git -C "$repo" stash -q -u 2>/dev/null; printf '%b' "$old" >> "$repo/$f"
  git -C "$repo" add -A && git -C "$repo" commit -qm "old debt"
  printf '%b' "$good" >> "$repo/$f"
  out="$(cd "$repo" && LINT_BASE=HEAD ./scripts/check.sh 2>&1)"; st=$?
  check "$name: old lint debt in a changed file is not judged" "$st" 0
  [ "$st" = 0 ] || printf '%s\n' "$out" | tail -20
  printf '%b' "$bad" >> "$repo/$f"
  out="$(cd "$repo" && LINT_BASE=HEAD ./scripts/check.sh 2>&1)"; st=$?
  check "$name: a new lint issue fails the gate" "$([ "$st" != 0 ] && echo failed)" failed
  git -C "$repo" checkout -q -- "$f"
  if [ -f "$repo/scripts/check-repo.sh" ]; then   # the example's own check: no print() in the package
    printf '\n\ndef shout() -> None:\n    """Print it."""\n    print("HELLO")\n' >> "$repo/$f"
    out="$(cd "$repo" && LINT_BASE=HEAD ./scripts/check.sh 2>&1)"; st=$?
    check "$name: its own check fails the gate, in its own words" \
      "$st/$(printf '%s\n' "$out" | tail -1 | grep -c "^$f:[0-9]*: no print() in the package: return the text")" 1/1
    git -C "$repo" checkout -q -- "$f"
  fi
  git -C "$repo" reset -q --hard HEAD~1
}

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
  # An empty first commit, so the gate's lint (which reads only what changed) sees every file.
  git -C "$repo" init -q && git -C "$repo" commit -q --allow-empty -m root && root="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" add -A && git -C "$repo" commit -qm example
  example="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" remote add origin "$origin" && git -C "$repo" push -q origin main && git -C "$repo" remote set-head origin -a >/dev/null

  out="$("$ROOT/install.sh" --local --commit --review none "$repo" 2>&1)"; st=$?
  check "$name: install.sh succeeds" "$st" 0
  [ "$st" = 0 ] || { printf '%s\n' "$out" | tail -5; continue; }

  seen=" "
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%:*}"; want="${line#*: }"; seen="$seen$key "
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
        check "$name: stack $want" "$got" "$want"
        # A make gate runs the audit its STACK line names.
        if grep -q '^STACK=' "$repo/scripts/check.sh"; then
          got="$(sed -n 's/^STACK="\([^"]*\)".*/\1/p' "$repo/scripts/check.sh")"
          check "$name: the gate audits for $want" "${got:-none}" "$want"
        fi ;;
      docs)
        check "$name: standards in $want/" "$([ -f "$repo/$want/engineering-standards.md" ] && echo yes)" yes
        check "$name: AGENTS.md names $want/" "$(grep -c "\`$want/engineering-standards.md\`" "$repo/AGENTS.md")" \
          "$(grep -c "\`docs/engineering-standards.md\`" "$ROOT/template/AGENTS-ticket-section.md")" ;;
      lessons)
        for lesson in $want; do
          check "$name: install preserves $lesson" "$(cmp -s "$ex/$lesson" "$repo/$lesson" && echo same)" same
          check "$name: a run reads $lesson" "$(python3 "$ROOT/local/lib/rules.py" "$repo" HEAD | tr '\0' '\n' | grep -Fc -- "$(tail -n 1 "$ex/$lesson")" | sed 's/^[1-9][0-9]*$/yes/')" yes
        done ;;
      template)
        got="$(pr_template "$repo" HEAD)"
        check "$name: PR template $want" "${got:-none}" "$want"
        if [ -n "$got" ]; then   # the runner keeps every line but comments and places its own parts
          parts="$TMP/$name-parts"; mkdir -p "$parts"
          echo "SUMMARY-MARK" > "$parts/summary"; echo "TICKET-MARK" > "$parts/ticket"; echo "GATE-MARK" > "$parts/verify"
          template_at "$repo" HEAD > "$TMP/$name-template.md"
          body="$(pr_body "$parts" "$TMP/$name-template.md")"
          lost=""; while IFS= read -r l; do case "$body" in *"$l"*) ;; *) lost="$l" ;; esac; done < <(sed '/^[[:space:]]*<!--/,/-->/d' "$TMP/$name-template.md")
          check "$name: a PR body keeps every template line but its comments" "$lost" ""
          check "$name: a PR body places summary, ticket and gate under the template's headings" \
            "$(printf '%s\n' "$body" | grep -c -e '^SUMMARY-MARK$' -e '^TICKET-MARK$' -e '^GATE-MARK$')/$(printf '%s\n' "$body" | grep -c '^## ticket-to-pr$')" "3/0"
        fi ;;
      *) fail "$name: unknown key '$key' in expect" ;;
    esac
  done < "$ex/expect"
  for key in gate stack docs template; do
    case "$seen" in *" $key "*) ;; *) fail "$name: expect has no $key line" ;; esac
  done

  # Merge the install, as a person would: then the runner's preflight finds every kit file.
  git -C "$repo" add -A && git -C "$repo" commit -qm "install the kit" && git -C "$repo" push -q origin main
  git -C "$repo" fetch -q origin
  check "$name: preflight finds the kit on origin/main" "$(base_missing "$repo" origin/main)" ""

  case "$mode" in
    native)
      gate="$(cd "$repo" && LINT_BASE="$root" ./scripts/check.sh 2>&1)"; st=$?
      check "$name: the gate passes" "$st" 0
      [ "$st" = 0 ] || printf '%s\n' "$gate" | tail -20
      debt "$name" "$repo" "$(sed -n 's/^stack: *//p' "$ex/expect")" ;;
    box)   # as installs run it: the box lints only uncommitted changes, so lint is checked natively
      if [ "$OLD_GIT" = 1 ]; then skip_old "$name: the gate passes in the box"; else
        "$ROOT/local/run.sh" --gate-only "$repo" >/dev/null 2>&1; st=$?
        check "$name: the gate passes in the box" "$st" 0
      fi ;;
  esac

  # Uninstall: the kit's files go and the repo's own files are as they were (gate output ignored).
  cp "$repo/scripts/check.sh" "$TMP/$name-gate"
  "$ROOT/install.sh" --uninstall "$repo" >/dev/null 2>&1
  check "$name: uninstall puts the example back" "$(git -C "$repo" diff --name-only "$example" | paste -sd, -)" ""

  # The local kit (the default with --local): the same gate, and nothing for git to see.
  git -C "$repo" reset -q --hard "$example"; git -C "$repo" clean -qfdx
  "$ROOT/install.sh" --local --review none "$repo" >/dev/null 2>&1
  check "$name: local kit: git sees nothing" "$(git -C "$repo" status --porcelain)" ""
  check "$name: local kit: complete" "$(kit_missing "$repo/.ticket-to-pr/kit")" ""
  check "$name: local kit: the same gate as a committed install" \
    "$(cmp -s "$TMP/$name-gate" "$repo/.ticket-to-pr/kit/scripts/check.sh" && echo same)" same
  case "$mode" in
    native)
      cp -R "$repo" "$TMP/$name-lk"; kit_copy "$repo/.ticket-to-pr/kit" "$TMP/$name-lk"
      gate="$(cd "$TMP/$name-lk" && LINT_BASE="$root" ./scripts/check.sh 2>&1)"; st=$?
      check "$name: local kit: the gate passes" "$st" 0
      [ "$st" = 0 ] || printf '%s\n' "$gate" | tail -20 ;;
    box)
      if [ "$OLD_GIT" = 1 ]; then skip_old "$name: local kit: the gate passes in the box"; else
        "$ROOT/local/run.sh" --gate-only "$repo" >/dev/null 2>&1; st=$?
        check "$name: local kit: the gate passes in the box" "$st" 0
      fi ;;
  esac
  "$ROOT/install.sh" --uninstall "$repo" >/dev/null 2>&1
  check "$name: local kit: uninstall leaves nothing" "$(git -C "$repo" status --porcelain --ignored)" ""
done

TP_END=1
echo
tests_end
