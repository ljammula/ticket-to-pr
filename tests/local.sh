#!/usr/bin/env bash
# Offline tests for the local runner's shell functions: no docker, no agent, no network.
#   bash tests/local.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TP_HOME="$TMP/tp-home" GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# A repo with an origin; the kit's files are written, not committed.
kit_files() {
  mkdir -p "$1/scripts" "$1/.claude/skills/tdd" "$1/.claude/skills/before-done" "$1/backlog"
  printf '#!/bin/sh\n' > "$1/scripts/check.sh"; chmod +x "$1/scripts/check.sh"
  echo kit > "$1/AGENTS.md"; echo tdd > "$1/.claude/skills/tdd/SKILL.md"; echo bd > "$1/.claude/skills/before-done/SKILL.md"
  printf 'id: T-1\ntitle: t\nstatus: draft\n' > "$1/backlog/T-1.md"
}
git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/repo" 2>/dev/null
echo app > "$TMP/repo/README.md"
git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -qm init && git -C "$TMP/repo" push -q origin main
kit_files "$TMP/repo"

# --- #23: preflight against the default branch -------------------------------------------------
check "base_missing: uncommitted install lists every kit file" \
  "$(base_missing "$TMP/repo" HEAD | paste -sd, -)" \
  "scripts/check.sh,AGENTS.md,.claude/skills/tdd/SKILL.md,.claude/skills/before-done/SKILL.md"

out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"; st=$?
check "work_ticket: uncommitted install fails" "$st" 1
has   "work_ticket: says the default branch lacks the files" "$out" "main ("
has   "work_ticket: names the gate" "$out" "  - scripts/check.sh"
has   "work_ticket: says to commit and merge" "$out" "Commit them and merge them into main on origin"
check "work_ticket: leaves no run folder behind" "$(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0

# Committed locally but not pushed: origin's main still lacks it.
git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -qm kit
out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"; st=$?
has   "work_ticket: committed but not merged on origin still fails" "$out" "lacks the kit's files"

git -C "$TMP/repo" update-index --chmod=-x scripts/check.sh && git -C "$TMP/repo" commit -qm noexec
git -C "$TMP/repo" push -q origin main
check "base_missing: gate committed without the executable bit" \
  "$(base_missing "$TMP/repo" HEAD)" "scripts/check.sh (not executable: git update-index --chmod=+x)"

git -C "$TMP/repo" update-index --chmod=+x scripts/check.sh && git -C "$TMP/repo" commit -qm exec
git -C "$TMP/repo" push -q origin main
check "base_missing: installed base lacks nothing" "$(base_missing "$TMP/repo" HEAD)" ""
# Past the preflight, the next check (the ticket is not status: ready) stops it before any agent.
out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"
has   "work_ticket: installed base passes the preflight" "$out" "is not status: ready"
case "$out" in *"lacks the kit"*) fail "work_ticket: installed base reports no missing files" ;; *) ok "work_ticket: installed base reports no missing files" ;; esac

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
