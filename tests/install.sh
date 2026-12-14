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

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
