#!/usr/bin/env bash
# shellcheck disable=SC2154  # run.sh provides the ticket and publication locals
# Publication: one publisher per ticket (locked_ticket), the claim made before the push, and its recovery
# (publish_pending). Sourced by run.sh, never run.

# A hard link claims a ticket before push. Keep it on ambiguous failures,
# even across cleanup. The key contains no remote URL or credentials.
publish_key() {
  local remote
  remote="$(git -C "$1" remote get-url --push origin 2>/dev/null)" || remote="$1"
  printf '%s\n%s\n' "$remote" "$(ticket_slug "$2")" | git hash-object --stdin
}

# publish_slot <slug>: publishing is one at a time on this machine, for a ticket of this name in any repository
# (a second, short lock on descriptor 7, held until run_one lets go). Two clones of one remote, however their
# URLs are written, then publish one after the other, and the second one's publish_clear sees the first's PR.
# It waits PUBLISH_WAIT seconds (said once), then ends the ticket.
publish_slot() {
  local f="$TP_HOME/publishing/publish-$1.lock" rc=0 try='import fcntl, sys, time
end = time.time() + float(sys.argv[1])
while True:
    try:
        fcntl.flock(7, fcntl.LOCK_EX | fcntl.LOCK_NB)
        sys.exit(0)
    except BlockingIOError:
        if time.time() >= end:
            sys.exit(75)
        time.sleep(0.2)'
  [ -z "${PUBLISH_SLOT:-}" ] || return 0
  { mkdir -p "${f%/*}" && exec 7>>"$f"; } 2>/dev/null || { ticket_end not-done "$1: cannot open $f for the publishing lock. Check that you can write there"; return 1; }
  PUBLISH_SLOT=1
  python3 -c "$try" 0 || rc=$?
  [ "$rc" = 0 ] && return 0
  say "$1: another run is publishing a ticket of this name; waiting up to ${PUBLISH_WAIT:-300} s"
  # In the background and waited for, as the box does: a TERM then acts at once (on_signal), and Ctrl-C leaves no traceback.
  python3 -c "$try" "${PUBLISH_WAIT:-300}" & PUBLISH_WAITER=$!
  rc=0; wait "$PUBLISH_WAITER" || rc=$?
  PUBLISH_WAITER=""
  [ "$rc" = 0 ] || ticket_end not-done "$1: still waiting for another run's publication after ${PUBLISH_WAIT:-300} s ($f is held; the built commit is in ${work:-the run folder}). A program of a run that ended may hold it: lsof $f. Retry when it ends"
  [ "$rc" = 0 ]
}

# publish_unlock: let go of both locks. Closing a descriptor does not release a lock a child of git still
# holds open (a credential-cache daemon lives 15 minutes), so unlock the open file first.
publish_unlock() {
  python3 -c 'import fcntl
for fd in (7, 8):
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    except OSError:
        pass' 2>/dev/null
  exec 7>&- 8>&-; PUBLISH_SLOT=""
}

# publish_pr <log dir> <dir> <base> <branch> <title> <body file>: open the PR (a draft unless TP_PR_READY=1)
# and print its URL. The one way a ticket's PR is opened, for a build and for recovery (a plan's PR: open_plan_pr). On a refusal it
# ends the ticket and fails.
publish_pr() {
  local draft=(--draft) url
  [ "${TP_PR_READY:-0}" != 1 ] || draft=()
  url="$(cd "$2" && gh pr create ${draft[@]+"${draft[@]}"} --base "$3" --head "$4" --title "$5" --body-file "$6" 2>"$1/pr.log")" || {
    term_text < "$1/pr.log" >&2
    ticket_end not-done "${5%%: *}: gh pr create failed (branch $4 is pushed; run the ticket again to retry)$(draft_hint)"; return 1; }
  printf '%s\n' "$url"
}

# claim_fields: the claim has every field recovery needs; else the ticket ends, naming the file. A claim
# with a field gone is never read as a push that did not land.
claim_fields() {
  local f slug branch stamp
  for f in plan branch commit target body body_hash subject; do
    [ -n "$(record_get "$claim" "$f")" ] || {
      ticket_end not-done "the publication claim $claim lacks \"$f\". Check branch \"$(record_get "$claim" branch)\" on origin and for a PR, then delete the claim to build again"; return 1; }
  done
  # A branch cut short is not a push that never landed: ticket/<slug>-<agent>-<the run's stamp>, and the body's
  # path names the run's folder, <stamp>-<slug>, so a stamp cut inside its last number is seen too.
  slug="$(ticket_slug "$t")"; branch="$(record_get "$claim" branch)"
  stamp="$(record_get "$claim" body)"; stamp="${stamp%/*}"; stamp="${stamp##*/}"; stamp="${stamp%-"$slug"}"
  [[ "$branch" =~ ^ticket/"$slug"-.+-"$stamp"$ && "$stamp" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]] && return 0
  ticket_end not-done "the publication claim $claim has a branch \"$branch\" that is not ticket/$slug-<agent>-<stamp>, with the stamp of its run's folder ($(record_get "$claim" body)). Check origin and for a PR, then delete the claim to build again"; return 1
}

# publish_row <row> <sha> <target>: the PR a claim's branch already has: its URL in $link when it is the
# one the claim made and is open; else the ticket ends, saying what to do.
publish_row() {
  local head base url state row="$1" open
  if [[ "$row" == *$'\n'* ]]; then   # closed and merged PRs are listed too: with one open, only it counts
    open="$(printf '%s\n' "$row" | awk -F'\t' '$4 == "OPEN"')"
    if [ -n "$open" ] && [[ "$open" != *$'\n'* ]]; then row="$open"
    elif [ -n "$open" ]; then ticket_end not-done "several open PRs have the head $ref. Close the extra ones, then retry"; return 1
    else ticket_end not-done "several PRs, none open, have the head $ref. Inspect them, then delete $claim to build again"; return 1; fi
  fi
  IFS=$'\t' read -r head base url state <<< "$row"
  case "$state" in
    (MERGED) ticket_end not-done "$url was merged. If its change is not wanted again, close the ticket; to build it again, delete $claim"; return 1 ;;
    (CLOSED) ticket_end not-done "$url was closed. To open it again, reopen it; to build the ticket again, delete $claim"; return 1 ;;
  esac
  if [ "$head" != "$2" ] || [ "$base" != "$3" ] || [ "$state" != OPEN ] || [[ "$url" != https://* ]]; then
    ticket_end not-done "the PR $url for $ref changed since the claim. Inspect it and $claim before retrying"; return 1
  fi
  link="$url"
}

# Under the ticket lock, verify GitHub before doing more work. Return 2
# only when the prior push demonstrably never landed.
publish_pending() {
  local ref sha target row tip link remote body
  claim_fields || return 1
  ref="$(record_get "$claim" branch)"; sha="$(record_get "$claim" commit)"
  target="$(record_get "$claim" target)"; body="$(record_get "$claim" body)"
  row="$(cd "$repo" && gh pr list --state all --head "$ref" --json isCrossRepository,headRefName,headRefOid,baseRefName,url,state |
    jq -sr --arg ref "$ref" 'if length != 1 or (.[0]|type) != "array" then error("invalid PR list") else .[0][] end | select(.isCrossRepository == false and .headRefName == $ref) | [.headRefOid,.baseRefName,.url,.state] | @tsv')" || {
    ticket_end not-done "cannot check GitHub for $ref. Retry when gh is available"; return 1; }
  if [ -n "$row" ]; then
    publish_row "$row" "$sha" "$target" || return 1
  else
    if ! remote="$(git -C "$repo" remote get-url --push origin)" ||
       ! tip="$(git -C "$repo" ls-remote -- "$remote" "refs/heads/$ref" 2>/dev/null)"; then
      ticket_end not-done "cannot verify the push of $ref. Retry when origin is reachable"; return 1
    fi
    if [ -z "$tip" ]; then
      rm -f "$claim" || { ticket_end not-done "cannot remove the claim $claim (the push of $ref never landed). Check that you can write there, then retry"; return 1; }
      return 2
    fi
    if [ "$tip" != "$sha"$'\t'"refs/heads/$ref" ] || [ ! -f "$body" ] ||
       [ "$(git hash-object --no-filters "$body")" != "$(record_get "$claim" body_hash)" ]; then
      ticket_end not-done "check $ref against $sha and the saved PR body at $body. Publication paused at $claim"; return 1
    fi
    publish_slot "$(ticket_slug "$t")" && publish_clear "$repo" "$(ticket_slug "$t")" || return 1
    link="$(publish_pr "${RUN_RECORD%/*}" "$repo" "$target" "$ref" "$(record_get "$claim" subject)" "$body")" || return 1
  fi
  [[ "$link" == https://* && "$link" != *[[:space:]]* ]] || { ticket_end not-done "check GitHub for $ref and retry"; return 1; }
  if [ "$(record_get "$claim" plan)" = yes ]; then
    ticket_end needs-human "Recovered $link. Reconcile the saved plan before approving another build" "$link"
    rm -f "$claim"; return 1
  fi
  ticket_end already-built "recovered the previous publication at $link" "$link"
  rm -f "$claim"
}

# Check again at publication. A different machine may have opened a draft
# since preflight, outside the scope of the local lock.
publish_clear() {
  local prs
  prs="$(code_prs "$1" "$2")" || { ticket_end not-done "could not check open PRs. Check gh and retry"; return 1; }
  [ -z "$prs" ] || { ticket_end not-done "another PR is open. Inspect it before publishing: $(printf '%s' "$prs" | cut -f2)"; return 1; }
}

# Record the exact commit and the checked body before the first network write.
publish_claim() {
  local sha digest slug plan=no
  slug="$(ticket_slug "$ticket")"
  publish_slot "$slug" && publish_clear "$repo" "$slug" || return 1
  if [ -n "${pdir:-}" ] || [ "${PLAN_APPROVE:-0}" = 1 ]; then plan=yes; fi
  if ! sha="$(git -C "$work" rev-parse HEAD)" || ! digest="$(git hash-object --no-filters "$1/body.md")"; then
    ticket_end not-done "$tid: cannot read the commit or the PR body for the publication claim"; return 1
  fi
  { record_row slug "$slug"; record_row plan "$plan"; record_row branch "$branch"; record_row commit "$sha"; record_row target "$default"
    record_row body "$1/body.md"; record_row body_hash "$digest"; record_row subject "$tid: $title"; } >> "$RUN_RECORD" || {
    ticket_end not-done "$tid: cannot write the publication claim to $RUN_RECORD"; return 1; }
  ln "$RUN_RECORD" "$claim" || { ticket_end not-done "cannot reserve publication at $claim"; return 1; }
}

# ticket_lock: take the lock on descriptor 8, or end the ticket saying why. flock belongs to the open
# descriptor: bash holds it across the build and publication, and it goes when the descriptor closes or
# the process dies, but a program the runner started keeps it until that program ends. No stale lock cleanup.
ticket_lock() {
  local err rc=0 file="${claim:+$claim.lock}"
  command -v python3 >/dev/null 2>&1 || {
    ticket_end not-done "could not lock $t: python3 is needed for the ticket lock and is not on PATH. Install it and retry"; return 1; }
  err="$(python3 -c 'import fcntl, sys
try:
    fcntl.flock(8, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(75)' 2>&1)" || rc=$?
  [ "$rc" = 0 ] && return 0
  if [ "$rc" = 75 ]; then
    ticket_end not-done "could not lock $t: something holds the lock${file:+ $file}. Another run may be going (ticket-to-pr status), or a program of a run that ended (kill -9) still holds it${file:+: lsof $file}. Retry when it ends"
  else
    ticket_end not-done "could not lock $t: $(printf '%s' "$err" | tail -1)"
  fi
  return 1
}

# locked_ticket: the ticket's lock is held on descriptor 8 (run_one opens it).
locked_ticket() {
  local prs rc
  ticket_lock || return 1
  if [ "$REVISE" = 0 ]; then
    if [ -f "$claim" ]; then
      rc=0; publish_pending || rc=$?
      [ "$rc" = 2 ] || return "$rc"
    fi
    prs="$(code_prs "$repo" "$(ticket_slug "$t")")" || {
      ticket_end not-done "could not check existing PRs. Check gh and retry"; return 1; }
    if [ -n "$prs" ]; then
      ticket_end already-built "existing PR, use --revise: $(printf '%s' "$prs" | cut -f2)" "$(printf '%s' "$prs" | sed -n '1p' | cut -f2)"
      return 0
    fi
  elif [ "$REVISE_ALL" = 1 ]; then revise_claim "$t" || return 3; fi
  build_ticket
}
