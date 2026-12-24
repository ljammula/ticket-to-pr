#!/usr/bin/env bash
# shellcheck extended-analysis=false  # these tests source the whole runner; the full analysis needs over 3 GB
# Offline tests for run.sh's edges (reviews 7, 8): a failed commit, gh signed out, closes() on BSD sed,
# docker compose, origin/HEAD unset, a git worktree's kit, hints for the OS, a failed fetch, plan-paths
# the agent edits, update from a worktree, live.sh's comment, tests/complexity.py. No docker, no network.
#   bash tests/run-minors.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT   # pwd -P: macOS /var is /private/var, as git names it
export TP_HOME="$TMP/tp-home" GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg" TP_EGRESS=off TP_RED_ON_BASE=off
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself
# shellcheck source=tests/gitattr.sh
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43 stops need_tools: here it runs as if it were new enough
old_git_pass

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1"; printf '  want it without: %s\n  got: %s\n' "$3" "$2" ;; *) ok "$1" ;; esac; }

# --- live.sh: the PR comment carries no log that holds a key's value (review 8) ---------------------
lv="$TMP/lv"; lvo="$TMP/lv.git"; git init -q --bare "$lvo"; git clone -q "$lvo" "$lv" 2>/dev/null
mkdir -p "$lv/.ticket-to-pr" "$lv/scripts"; echo LIVE_KEY > "$lv/.ticket-to-pr/secrets"
printf '#!/bin/sh\n' > "$lv/scripts/check-live.sh"; chmod +x "$lv/scripts/check-live.sh"
git -C "$lv" add -A; git -C "$lv" commit -qm a; git -C "$lv" push -q origin main HEAD:refs/pull/1/head; git -C "$lv" remote set-head origin -a >/dev/null
live() {  # live <what the box prints>: the comment live.sh posts
  ( # shellcheck source=local/live.sh
    . "$ROOT/local/live.sh"; old_git_pass; set +e
    need_docker() { :; }; repo_memory() { :; }; ensure_image() { :; }
    # shellcheck disable=SC2329  # called by main_live
    box() { printf '%s\n' "$LIVE_OUT"; return 1; }
    gh() { while [ $# -gt 0 ]; do [ "$1" != --body-file ] || cat "$2" >&3; shift; done; }
    TP_HOME="$(mktemp -d "$TMP/lh.XXXXXX")" LIVE_KEY=sk-live-0123456789abcdef LIVE_OUT="$1" main_live --yes "$lv" 1 3>&1 >/dev/null 2>&1 )
}
out="$(live 'auth failed for key sk-live-0123456789abcdef')"
has   "live.sh: a key's value in the log: the verdict only" "$out" "The log is not posted: it holds the value of a key."
hasnt "  and not the value" "$out" "sk-live-0123456789abcdef"
out="$(live 'assertion failed: 2 != 3')"
has   "live.sh: no key in the log: its end is posted" "$out" "assertion failed: 2 != 3"
check "  the comment starts with the runner's marker (claude.yml skips it)" "$(head -1 <<<"$out")" "<!-- ticket-to-pr live -->"
# The box's settings from the repo's config file reach it, as they reach a run's (issue 213).
lv_was="$(git -C "$lv" rev-parse HEAD)"
printf 'TP_BOX_CPUS=2\nTP_BOX_MEMORY=5g\nTP_GATE_TIMEOUT=77\nTP_BOX_WAIT=off\n' > "$lv/.ticket-to-pr/config"
git -C "$lv" add -A; git -C "$lv" commit -qm config; git -C "$lv" push -q origin main
printf 'TP_BOX_CPUS=1\nTP_GATE_TIMEOUT=1\n' > "$lv/.ticket-to-pr/config"   # what a PR checked out here could hold
# shellcheck disable=SC2030,SC2031  # the settings are this subshell's
lv_box() {  # lv_box [<setting>=<value> in your shell]...: what live.sh says and the box it starts, in a VM of 8 GB and 8 cores
  ( unset TP_BOX_CPUS TP_BOX_MEMORY TP_GATE_TIMEOUT TP_BOX_WAIT; export XDG_CONFIG_HOME="$TMP/no-config" DOCKER_HOST="unix:///x/.colima/ticket-to-pr/docker.sock"
    for kv in "$@"; do export "${kv?}"; done
    . "$ROOT/local/live.sh"; old_git_pass; set +e
    need_docker() { :; }; ensure_image() { :; }; others_since() { :; }; colima() { echo "colima $*"; }
    docker() { case "$*" in *NCPU*) echo 8 ;; *MemTotal*) echo 8589934592 ;; esac; }
    # shellcheck disable=SC2329  # called by main_live
    box() { echo "box: $BOX_CPUS $BOX_MEMORY $5 $ROOM_WAIT"; return 0; }
    gh() { while [ $# -gt 0 ]; do [ "$1" != --body-file ] || cat "$2" >&3; shift; done; }
    TP_HOME="$(mktemp -d "$TMP/lh.XXXXXX")" LIVE_KEY=sk-live-0123456789abcdef main_live --yes "$lv" 1 3>&1 2>&1 )
}
out="$(lv_box)"
has   "live.sh: cores, memory, time limit and wait come from the default branch's config" "$out" "box: 2 5g 77 off"
has   "  and it says what the box gets" "$out" "box: 5g of memory, 2 cores, 77 seconds"
has   "  your shell wins" "$(lv_box TP_BOX_CPUS=3)" "box: 3 5g 77 off"
has   "  one that is empty there is not set" "$(lv_box TP_GATE_TIMEOUT= TP_BOX_MEMORY= TP_BOX_WAIT= TP_BOX_CPUS=)" "box: 2 5g 77 off"
has   "  more cores than the VM has stop it" "$(lv_box TP_BOX_CPUS=9)" "TP_BOX_CPUS is 9, but the docker VM has 8 cores"
# The old memory file: the default branch's too, never the checkout's; and with no other run going the VM grows for it.
echo 12g > "$lv/.ticket-to-pr/memory"; echo '# none' > "$lv/.ticket-to-pr/config"; git -C "$lv" add -A; git -C "$lv" commit -qm memory; git -C "$lv" push -q origin main
echo 2g > "$lv/.ticket-to-pr/memory"; out="$(lv_box)"
has   "live.sh: the old memory file is the default branch's" "$out" "box:  12g 1800 on"
has   "  and the VM is restarted for it" "$out" "restarting it bigger"
git -C "$lv" rm -q -f .ticket-to-pr/memory
echo 'TP_NOPE=1' > "$lv/.ticket-to-pr/config"; git -C "$lv" commit -qam broken; git -C "$lv" push -q origin main
out="$(lv_box)"
has   "live.sh: a config that does not read stops it, naming the default branch's file and line" "$out" "/origin-main/.ticket-to-pr/config line 1: 'TP_NOPE' is not a setting"
hasnt "  with no box and no comment" "$out" "box:"
git -C "$lv" reset -q --hard "$lv_was"; git -C "$lv" push -q -f origin main
# review 9: the box with the keys gets the PR's history and the default branch's, never your other
# branches (an old .env on one) or their objects.
git -C "$lv" checkout -q -b private; echo 'KEY=old' > "$lv/.env"; git -C "$lv" add -f .env; git -C "$lv" commit -qm env
secret="$(git -C "$lv" rev-parse HEAD)"; git -C "$lv" checkout -q main
out="$( ( . "$ROOT/local/live.sh"; old_git_pass; set +e
    need_docker() { :; }; repo_memory() { :; }; ensure_image() { :; }
    # shellcheck disable=SC2329  # called by main_live
    box() { echo "refs: $(git -C "$2" for-each-ref --format='%(refname)' | paste -sd' ' -)"; echo "head: $(git -C "$2" rev-parse HEAD)"
            git -C "$2" cat-file -e "$secret" 2>/dev/null && echo "private commit: there"; return 0; }
    gh() { while [ $# -gt 0 ]; do [ "$1" != --body-file ] || cat "$2" >&3; shift; done; }
    TP_HOME="$(mktemp -d "$TMP/lh.XXXXXX")" LIVE_KEY=sk-live-0123456789abcdef main_live --yes "$lv" 1 3>&1 >/dev/null 2>&1 ) )"
has   "live.sh: the box's copy holds the PR and the default branch" "$out" "refs: refs/remotes/origin/main refs/remotes/origin/pr/1"
has   "  checked out at the PR" "$out" "head: $(git -C "$lv" rev-parse origin/pr/1)"
hasnt "  and not your other branch's commits" "$out" "private commit: there"
# review 10: the log's end in a fence nothing in it closes; the PR's subjects reach your terminal
# without escape codes; the PR's copy is gone after the box.
out="$(live "$(printf 'x\n```\n@team <!-- y')")"
has   "live.sh: the log in a longer fence" "$out" '````text'
hasnt "  no comment opener" "$out" "<!-- y"
git -C "$lv" checkout -q main; git -C "$lv" commit -q --allow-empty -m "$(printf 'ok\033[2J \342\200\256gnp.exe\302\233')"
git -C "$lv" push -q origin HEAD:refs/pull/2/head
lh="$(mktemp -d "$TMP/lh.XXXXXX")"
out="$( ( . "$ROOT/local/live.sh"; old_git_pass; set +e
    need_docker() { :; }; repo_memory() { :; }; ensure_image() { :; }
    # shellcheck disable=SC2329  # called by main_live
    box() { return 0; }
    TP_HOME="$lh" LIVE_KEY=sk-live-0123456789abcdef main_live --yes --no-comment "$lv" 2 2>&1 >/dev/null ) | od -c)"
has   "live.sh: a PR's subject is shown" "$out" "o   k"
hasnt "  without its escape code" "$out" "033"
hasnt "  or its bidi override" "$out" "342 200 256"
hasnt "  or a C1 control" "$out" "302 233"
check "live.sh: the PR's copy is removed after the box" "$(ls -d "$lh"/runs/*/work 2>/dev/null)" ""

TP_END=1
