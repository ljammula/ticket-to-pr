#!/usr/bin/env bash
# Offline tests for install.sh's gate choice: the repo's make targets or the kit's stack gate.
#   bash tests/install.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# repo <name> <makefile text> [stack file]: a fresh git repo
repo() {
  local d="$TMP/$1"; git init -q "$d"
  [ -z "$2" ] || printf '%b' "$2" > "$d/Makefile"
  [ -z "${3:-}" ] || touch "$d/$3"
  echo "$d"
}
targets_of() { sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p' "$1/scripts/check.sh"; }
stack_of()   { sed -n 's/^STACK="\([^"]*\)".*/\1/p' "$1/scripts/check.sh"; }
install() { "$ROOT/install.sh" --local "$@" 2>&1; }

# Like swiftwren: check is fmt/vet, test is the unit tests, verify needs Docker.
d="$(repo sw 'VERSION := 1\n.PHONY: check test verify\ncheck: fmt vet\n\tgo vet ./...\ntest:\n\tgo test ./...\nverify: up\n\tdocker compose up\nfmt vet up:\n\ttrue\n' go.mod)"
out="$(install "$d")"
check "check and test, not verify" "$(targets_of "$d")" "check test"
check "the Go audit" "$(stack_of "$d")" "go"
has   "says which gate" "$out" "gate      make check test, then the go dependency audit"
has   "next steps name the targets" "$out" "it runs make check test"
check "no kit .golangci.yml beside a make gate" "$([ -e "$d/.golangci.yml" ] && echo there)" ""
check "the gate is executable" "$([ -x "$d/scripts/check.sh" ] && echo yes)" "yes"

# Like todo-kafka-service: test, and verify (integration).
d="$(repo tk '.PHONY: test verify\ntest:\n\tgo test ./...\nverify:\n\tdocker compose up\n' go.mod)"
out="$(install "$d")"
check "test only, when there is no check or lint" "$(targets_of "$d")" "test"
has   "warns that the gate does not lint" "$out" "this gate does not lint"

d="$(repo li 'lint:\n\ttrue\ntest:\n\ttrue\n' package.json)"
install "$d" >/dev/null
check "lint when there is no check" "$(targets_of "$d")" "lint test"
check "the Node audit" "$(stack_of "$d")" "node"

d="$(repo ve 'verify:\n\ttrue\nci:\n\ttrue\n' pyproject.toml)"
install "$d" >/dev/null
check "verify when there is no check, lint or test" "$(targets_of "$d")" "verify"

d="$(repo none 'build:\n\ttrue\n' go.mod)"
install "$d" >/dev/null
check "no gate target: the kit's stack gate" "$(diff -q "$ROOT/stacks/go/check.sh" "$d/scripts/check.sh" >/dev/null && echo same)" "same"
check "the stack gate keeps the kit .golangci.yml" "$([ -e "$d/.golangci.yml" ] && echo there)" "there"

d="$(repo opt 'check:\n\ttrue\ntest:\n\ttrue\n' go.mod)"
install --make none "$d" >/dev/null
check "--make none: the kit's stack gate" "$(diff -q "$ROOT/stacks/go/check.sh" "$d/scripts/check.sh" >/dev/null && echo same)" "same"
d="$(repo pick 'check:\n\ttrue\n' go.mod)"
install --make "lint unit" "$d" >/dev/null
check "--make picks the targets" "$(targets_of "$d")" "lint unit"
d="$(repo bad 'check:\n\ttrue\n' go.mod)"
out="$(install --make 'test; rm -rf /' "$d")"; st=$?
check "--make refuses a non-target" "$st" 2

d="$(repo keep 'check:\n\ttrue\n' go.mod)"; mkdir -p "$d/scripts"; echo mine > "$d/scripts/check.sh"
install "$d" >/dev/null
check "an existing check.sh is kept" "$(cat "$d/scripts/check.sh")" "mine"

# A repo with no single stack: install goes on with a make gate, and the gate runs.
d="$(repo mixed 'check:\n\t@echo ran-check\ntest:\n\t@echo ran-test\n' go.mod)"; touch "$d/package.json"
out="$(install "$d")"; st=$?
check "mixed stacks with a Makefile: installs" "$st" 0
check "mixed stacks: no audit" "$(stack_of "$d")" ""
out="$("$d/scripts/check.sh" 2>&1)"; st=$?
check "the gate passes" "$st" 0
check "the gate runs the targets in order" "$(printf '%s\n' "$out" | grep '^ran-' | paste -sd, -)" "ran-check,ran-test"
has   "the gate says the audit is the repo's to add" "$out" "add the repo's own audit"
printf 'check:\n\t@echo ran-check\ntest:\n\t@exit 3\n' > "$d/Makefile"
out="$("$d/scripts/check.sh" 2>&1)"; st=$?
check "a failing target fails the gate" "$st" 2
case "$out" in *"ALL CHECKS PASSED"*) fail "a failing target: no pass line" ;; *) ok "a failing target: no pass line" ;; esac

# --update leaves a make gate alone and does not call it stale.
out="$("$ROOT/install.sh" --update --check "$TMP/sw" 2>&1)"
case "$out" in *"differs   scripts/check.sh"*) fail "--update: a make gate is not reported as differing" ;; *) ok "--update: a make gate is not reported as differing" ;; esac

# --- the docs folder ---------------------------------------------------------------------------
d="$(repo dd '' go.mod)"
out="$(install "$d")"
check "default docs/: the standards there" "$([ -f "$d/docs/engineering-standards.md" ] && echo yes)" "yes"
has   "says which docs folder" "$out" "docs      docs/"

d="$(repo docdir '' go.mod)"; mkdir -p "$d/doc"; touch "$d/doc/README.md"
out="$("$ROOT/install.sh" --review none "$d" 2>&1)"
check "a repo with doc/ and no docs/: the standards in doc/" "$([ -f "$d/doc/engineering-standards.md" ] && echo yes)" "yes"
check "  and no docs/ folder made" "$([ -e "$d/docs" ] && echo made)" ""
check "  AGENTS.md names doc/" "$(grep -c 'doc/engineering-standards.md' "$d/AGENTS.md")" "$(grep -c 'docs/engineering-standards.md' "$ROOT/template/AGENTS-ticket-section.md")"
check "  AGENTS.md never names docs/" "$(grep -c 'docs/' "$d/AGENTS.md")" 0
check "  the skills name doc/" "$(cat "$d/.claude/skills/tdd/SKILL.md" "$d/.claude/skills/before-done/SKILL.md" | grep -c 'docs/')" 0
check "  Claude's deny rules name doc/" "$(grep -c '(doc/engineering-standards.md)' "$d/.claude/settings.json")" 2
out="$("$ROOT/install.sh" --update --check "$d" 2>&1)"; st=$?
check "  --update finds doc/ and calls it current" "$st" 0
has   "  --update reports the doc/ standards" "$out" "current   doc/engineering-standards.md"

d="$(repo pickdocs '' go.mod)"
install --docs handbook/eng "$d" >/dev/null
check "--docs picks the folder" "$([ -f "$d/handbook/eng/engineering-standards.md" ] && echo yes)" "yes"
check "  AGENTS.md names it" "$(grep -c 'handbook/eng/engineering-standards.md' "$d/AGENTS.md")" "$(grep -c 'docs/engineering-standards.md' "$ROOT/template/AGENTS-ticket-section.md")"
for bad in ../x /etc a/../b; do
  d="$(repo "bad$RANDOM" '' go.mod)"; install --docs "$bad" "$d" >/dev/null; st=$?
  check "--docs refuses $bad" "$st" 2
done

# The guard protects the standards and design guide in any folder.
PROTECTED="$(sed -n "s/^PROTECTED='\(.*\)'$/\1/p" "$ROOT/local/lib/guard.sh")"
for f in docs/engineering-standards.md doc/engineering-standards.md doc/design-guide/api.md; do
  check "guard protects $f" "$(echo "$f" | grep -cE "$PROTECTED")" 1
done
check "guard leaves doc/notes.md alone" "$(echo doc/notes.md | grep -cE "$PROTECTED")" 0
check "guard patterns match in ticket.yml" "$(sed -n "s/^  PROTECTED: '\(.*\)'$/\1/p" "$ROOT/.github/workflows/ticket.yml")" "$PROTECTED"

# --- Makefile lookup: make's file order, and included files ----------------------------------------
d="$(repo gnu 'build:\n\ttrue\n' go.mod)"; printf 'check:\n\ttrue\ntest:\n\ttrue\n' > "$d/GNUmakefile"
install "$d" >/dev/null
check "GNUmakefile wins over Makefile, as in make" "$(targets_of "$d")" "check test"
# shellcheck disable=SC2016  # $(SHARED) is make syntax, kept literal
d="$(repo inc 'include mk/*.mk\n-include local.mk\ninclude $(SHARED)/x.mk\nverify:\n\ttrue\n' go.mod)"
mkdir -p "$d/mk"; printf 'check:\n\ttrue\n' > "$d/mk/lint.mk"; printf 'test:\n\ttrue\n' > "$d/mk/test.mk"
install "$d" >/dev/null
check "targets in included files (a glob; a missing -include and a variable path are skipped)" "$(targets_of "$d")" "check test"
d="$(repo loop 'include a.mk\n' go.mod)"; printf 'include Makefile\ntest:\n\ttrue\n' > "$d/a.mk"
install "$d" >/dev/null
check "an include loop ends" "$(targets_of "$d")" "test"

# --- uninstall: install, then uninstall, leaves the repo as it was -------------------------------
# roundtrip <name> <install options...>: a repo with its own AGENTS.md text and .gitignore line,
# committed; install; uninstall; then the working tree must equal that commit.
roundtrip() {
  local name="$1"; shift
  local d; d="$(repo "$name" 'check:\n\ttrue\ntest:\n\ttrue\n' go.mod)"
  printf '# My repo\n\nOur rules.\n' > "$d/AGENTS.md"; printf 'bin/\n' > "$d/.gitignore"; mkdir -p "$d/doc"; echo x > "$d/doc/README.md"
  git -C "$d" add -A && git -C "$d" commit -qm before
  "$ROOT/install.sh" "$@" "$d" >/dev/null 2>&1
  [ -n "$(git -C "$d" status --porcelain)" ] || { fail "$name: install changed nothing"; return; }
  out="$("$ROOT/install.sh" --uninstall "$d" 2>&1)"
  check "$name: uninstall puts the repo back as it was" "$(git -C "$d" status --porcelain)" ""
  echo "$d"
}
d="$(roundtrip un-local --local --review none | tail -1)"
roundtrip un-actions --review claude >/dev/null
roundtrip un-hook --local --review none --hook >/dev/null
roundtrip un-stackgate --local --review none --make none >/dev/null
hooks="$(git -C "$TMP/un-hook" rev-parse --git-path hooks)"; case "$hooks" in /*) ;; *) hooks="$TMP/un-hook/$hooks" ;; esac
check "uninstall removes the kit's pre-push hook" "$([ -e "$hooks/pre-push" ] && echo there)" ""

# A repo with no AGENTS.md before: the kit's stub goes with the block.
d="$(repo un-stub '' go.mod)"; git -C "$d" add -A; git -C "$d" commit -qm before
install "$d" >/dev/null; "$ROOT/install.sh" --uninstall "$d" >/dev/null 2>&1
check "uninstall removes an AGENTS.md that was only the kit's stub" "$(git -C "$d" status --porcelain)" ""

# Edited files stay, and are named; the person's tickets and settings stay.
d="$(repo un-edit 'check:\n\ttrue\n' go.mod)"; git -C "$d" add -A; git -C "$d" commit -qm before
install "$d" >/dev/null
echo "# my tweak" >> "$d/scripts/check.sh"; echo "more" >> "$d/.claude/skills/tdd/SKILL.md"
mkdir -p "$d/.ticket-to-pr"; echo 6g > "$d/.ticket-to-pr/memory"; printf 'id: T-1\n' > "$d/backlog/T-001-x.md"
out="$("$ROOT/install.sh" --uninstall "$d" 2>&1)"
has   "uninstall keeps an edited gate and says so" "$out" "kept      scripts/check.sh"
has   "uninstall keeps an edited skill" "$out" "kept      .claude/skills/tdd/SKILL.md"
check "  the edited gate is still there" "$(tail -1 "$d/scripts/check.sh")" "# my tweak"
check "uninstall keeps .ticket-to-pr/ settings" "$(cat "$d/.ticket-to-pr/memory")" "6g"
check "uninstall keeps tickets" "$([ -f "$d/backlog/T-001-x.md" ] && echo yes)" "yes"
check "  but removes the kit's ticket template" "$([ -e "$d/backlog/TEMPLATE.md" ] && echo there)" ""

# --check changes nothing.
d="$(repo un-check 'test:\n\ttrue\n' go.mod)"; git -C "$d" add -A; git -C "$d" commit -qm before
install "$d" >/dev/null; git -C "$d" add -A; git -C "$d" commit -qm installed
out="$("$ROOT/install.sh" --uninstall --check "$d" 2>&1)"
check "uninstall --check changes nothing" "$(git -C "$d" status --porcelain)" ""
has   "uninstall --check says what would go" "$out" "would remove scripts/check.sh"
d="$(repo un-none '' go.mod)"; "$ROOT/install.sh" --uninstall "$d" >/dev/null 2>&1; st=$?
check "uninstall where there is no kit: refused" "$st" 1

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
