#!/usr/bin/env bash
# shellcheck disable=SC2154  # run.sh provides the ticket and publication locals
# What became of each ticket, and ticket-to-pr status: the tickets on this machine that are running or
# wait for a person, over all repos. Sourced by run.sh, never run.
#
# A run's record is <run>/status.tsv, "key<TAB>value" rows; no box mounts it, so an agent cannot write it:
#   started, pid, process, repo, ticket, id, title   from run_record, when the run starts (process: when that
#                                           pid's process started, since a pid is used again once its run is gone)
#   state, message                          from ticket_end, when it ends
#   url                                     from record_pr: its PR, once it has one
#   waiting                                 from box: what the run's next box waits for (room_note); empty once it starts (an attempt of best of N writes its run's)
#   conflict                                the files its PR conflicted with the default branch in when the run ended
#   settled                                 from status, once that PR is merged or closed: not asked about again
# A record with no state is a run in progress, or one that was killed (Ctrl-C and TERM leave "interrupted"). A new state needs a line in
# status_wait only when a person has something to do about it.

RUN_RECORD=""   # the current run's record

# run_record <run> <repo> <ticket>: start the run's record. An attempt of best of N is part of its run's.
run_record() {
  ! bo_own || return 0
  local id; id="$(field id "$3" | tr -cd '[:alnum:]-')"
  RUN_RECORD="$1/status.tsv"
  if [ -f "$RUN_RECORD" ] && [ "$1" = "${queued_run:-}" ]; then
    record_row phase build >> "$RUN_RECORD"; return
  fi
  { record_row started "$(date +%s)"; record_row pid "$$"; record_row process "$(process_start "$$")"
    record_row repo "$2"; record_row ticket "$3"
    record_row id "${id:-$(basename "$3" .md | tr -cd '[:alnum:]-')}"; record_row title "$(field title "$3")"; } > "$RUN_RECORD"
}
record_row() { printf '%s\t%s\n' "$1" "$(printf '%s' "$2" | tr '\t\n' '  ')"; }
record_get() { awk -F'\t' -v k="$2" '$1 == k { v = $2 } END { print v }' "$1"; }   # record_get <record> <key>: its last value

# ticket_end <state> <message> [<PR url>]: how a ticket ended: its result line ("NOT DONE T-1 ...": the
# state in capitals, then the message) on the terminal, and the same in the run's record. Every end
# of a ticket goes through here. Cleanup archives this record.
ticket_end() {
  say "$(printf '%s' "$1" | tr 'a-z-' 'A-Z ') $2"
  [ -f "$RUN_RECORD" ] || return 0
  [ -z "${3:-}" ] || record_pr "$3"
  { record_row ended "$(date +%s)"; record_row message "$2"; record_row state "$1"; } >> "$RUN_RECORD"
}

# record_pr <url>: the PR a run made or works on; its record keeps it however the run ends.
record_pr() { [ ! -f "$RUN_RECORD" ] || record_row url "$1" >> "$RUN_RECORD"; }

process_start() { TZ=UTC0 LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null || true; }   # process_start <pid>, in UTC whatever the caller's zone: nothing when there is none

# status_alive <record>: the process that started the run is still there.
status_alive() {
  local was; was="$(record_get "$1" process)"
  [ -n "$was" ] && [ "$(process_start "$(record_get "$1" pid)")" = "$was" ]
}

# status_running <run>: how long a run has been going, and its current step's log: the one last written to.
status_running() {
  local log
  # shellcheck disable=SC2012  # the runner's own file names
  log="$(ls -t "$1"/*.log "$1"/attempt-*/*.log 2>/dev/null | head -1)"
  local wait; wait="$(record_get "$1/status.tsv" waiting)"
  printf '%s min so far%s%s\n' "$(( ($(date +%s) - $(record_get "$1/status.tsv" started)) / 60 ))" "${wait:+, waiting for room in the VM: $wait}" "${log:+, now: tail -f $log}"
}

# ci_billing <pr url>: succeeds when every failed check of the PR is a job GitHub did not start for billing
# (its annotation says so). Fails when any other check failed or when gh cannot tell.
ci_billing() {
  local repo urls u id n=0
  repo="$(printf '%s' "$1" | sed -E 's#^https?://[^/]+/([^/]+/[^/]+)/pull/.*#\1#')"
  urls="$(gh pr view "$1" --json statusCheckRollup --jq '.statusCheckRollup[]?
    | select((.conclusion // .state) | IN("FAILURE", "ERROR", "TIMED_OUT")) | .detailsUrl // "-"' 2>/dev/null)" || return 1
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    id="${u##*/job/}"; case "$id" in ''|*[!0-9]*) return 1 ;; esac
    gh api "repos/$repo/check-runs/$id/annotations" --jq '.[].message' 2>/dev/null \
      | grep 'The job was not started because recent account payments have failed or your spending limit needs to be increased' >/dev/null || return 1   # reads all: grep -q would SIGPIPE gh
    n=$((n + 1))
  done <<< "$urls"
  [ "$n" -gt 0 ]
}

# status_pr <url> [<files>]: what a PR waits for; nothing only when gh says that it is merged or closed.
# <files>: those the run's record says it conflicted in; GitHub says whether it still does.
status_pr() {
  local state draft ci row merge
  row="$(gh pr view "$1" --json state,isDraft,statusCheckRollup,mergeable --jq '[.state, .isDraft,
    ([.statusCheckRollup[]? | .conclusion // .state] | any(IN("FAILURE", "ERROR", "TIMED_OUT"))), .mergeable] | @tsv' 2>/dev/null)" || row=""
  IFS=$'\t' read -r state draft ci merge <<< "$row"
  case "$state" in
    OPEN) ;;
    MERGED|CLOSED) return 0 ;;
    *) echo "PR, state unknown (gh could not read it): $1"; return 0 ;;
  esac
  [ "$ci" != true ] || if ci_billing "$1"; then ci=billing; fi
  local ci_text=""
  case "$ci" in
    true) ci_text=", CI failed" ;;
    billing) ci_text=", CI did not start (GitHub billing)" ;;
  esac
  printf '%s%s%s: %s\n' "$([ "$draft" = true ] && echo "draft PR to read" || echo "PR ready for review")" "$ci_text" \
    "$([ "$merge" != CONFLICTING ] || echo ", conflicts with the default branch${2:+ ($2)}")" "$1"
}

# runner_cmd: how to start the runner from a terminal here: its command, or this file where it is not installed.
runner_cmd() { if command -v ticket-to-pr >/dev/null; then echo ticket-to-pr; else printf '%q\n' "$HERE/run.sh"; fi; }

# status_wait <run> <state>: what an ended run waits for from a person; nothing when it waits for nobody.
status_wait() {
  local rec="$1/status.tsv" url repo ticket id pr
  url="$(record_get "$rec" url)"; repo="$(record_get "$rec" repo)"; ticket="$(record_get "$rec" ticket)"; id="$(record_get "$rec" id)"
  if [ -n "$url" ]; then
    [ -z "$(record_get "$rec" settled)" ] || return 0
    pr="$(status_pr "$url" "$(record_get "$rec" conflict)")"
    if [ -z "$pr" ]; then record_row settled yes >> "$rec"; return 0; fi
    printf '%s\n' "$pr"
  fi
  case "$2" in
    done|planned|already-built|no-comments|answered) ;;   # its PR says it all; done with no PR: --no-pr asked for no more than the commit
    plan-*)
      [ -n "$url" ] || ! plan_waiting "$repo" "$id" || printf 'plan to read: %s\nthen: cd %q && %s --approve %q\n' "$repo/$PLANS/$id" "$repo" "$(runner_cmd)" "$ticket" ;;
    *)   # it did not get done: it waits until it is run again, taken off "status: ready", or gone
      grep -qE '^status:[[:space:]]*ready([[:space:]]|$)' "$ticket" 2>/dev/null || return 0
      if [ "$2" = stopped ] && [ "$(record_get "$rec" phase)" = preflight ]; then echo "stopped during preflight or waiting for a turn. Check doctor and retry."
      elif [ "$2" = stopped ] && [ "${1%/*}" = "$TP_HOME/history" ]; then echo "stopped with no result"
      elif [ "$2" = stopped ]; then echo "stopped with no result (killed or restarted). Work kept in $1"
      else echo "$(printf '%s' "$2" | tr - ' '): $(record_get "$rec" message)"; fi
      if [ "${1%/*}" = "$TP_HOME/history" ]; then echo "Archived record only. Run files removed."; fi
      [ ! -s "$1/needs-human.md" ] || head -3 "$1/needs-human.md" ;;
  esac
}

# status_entry <run> <text>: a ticket's lines in the list.
status_entry() {
  local rec="$1/status.tsv"
  printf '  %s  %s  %s\n' "$(record_get "$rec" id)" "$(basename "$(record_get "$rec" repo)")" "$(record_get "$rec" title)"
  printf '%s\n' "$2" | sed 's/^/      /'
}

# sub_status: ticket-to-pr status: the last run of each ticket and open PRs, newest first.
# Changes nothing but a record's settled row.
sub_status() {
  local run rec key state text link seen=$'\n' running="" waiting=""
  while IFS= read -r run; do
    run="$TP_HOME/runs/$run"
    [ -f "$run/status.tsv" ] || run="$TP_HOME/history/${run##*/}"
    rec="$run/status.tsv"; [ -f "$rec" ] || continue
    key="$(record_get "$rec" repo)"$'\t'"$(record_get "$rec" ticket)"
    link="$(record_get "$rec" url)"
    if [ -n "$link" ]; then
      seen="$seen$key"$'\n'
      key="url:$link"
    fi
    state="$(record_get "$rec" state)"
    if [ -z "$state" ] && status_alive "$rec"; then
      seen="$seen$key"$'\n'
      running="$running$(status_entry "$run" "$(status_running "$run")")"$'\n'; continue
    fi
    case "$seen" in *$'\n'"$key"$'\n'*) continue ;; esac
    seen="$seen$key"$'\n'
    text="$(status_wait "$run" "${state:-stopped}")"
    [ -z "$text" ] || waiting="$waiting$(status_entry "$run" "$text")"$'\n'
  done < <(find "$TP_HOME/runs" "$TP_HOME/history" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sed 's|.*/||' | LC_ALL=C sort -ru)
  { [ -z "$running" ] || printf 'RUNNING\n%s\n' "$running"
    [ -z "$waiting" ] || printf 'NEEDS YOU\n%s\n' "$waiting"
    [ -n "$running$waiting" ] || echo "nothing is running and nothing waits for you"; } | term_text
}

# Reserve a run before checking credentials, Docker or the base. A killed batch
# leaves one record per input, including tickets whose turn never came.
queue_tickets() {
  local file dir
  bo_own && return 0
  for file in "$@"; do
    dir="$TP_HOME/runs/$(date +%Y%m%d-%H%M%S)-$$$RANDOM-$(ticket_slug "$file")"
    mkdir -p "$TP_HOME/runs" && mkdir -m 700 "$dir" || return 1
    run_record "$dir" "$repo" "$file" || return 1
    record_row phase preflight >> "$RUN_RECORD" || return 1
    queued+=("$dir")
  done
}

# Retain metadata only. Never discard the original if archiving fails.
remove_run() {
  local dst="$TP_HOME/history/${1##*/}"
  if [ -f "$1/status.tsv" ]; then
    (umask 077; mkdir -p "$dst") && cp "$1/status.tsv" "$dst/status.$$.tmp" &&
      mv "$dst/status.$$.tmp" "$dst/status.tsv" || return 1
  fi
  rm_tree "$1"
}

# Machine-readable history, including failed starts and pruned runs.
sub_history() {
  python3 - "$TP_HOME" <<'PY'
import json
import sys
from pathlib import Path

home = Path(sys.argv[1])
names = {p.parent.name for folder in ("runs", "history")
         for p in (home / folder).glob("*/status.tsv")}
for name in sorted(names):
    path = home / "runs" / name / "status.tsv"
    try:
        stream = path.open(errors="replace")
    except FileNotFoundError:
        path = home / "history" / name / "status.tsv"
        stream = path.open(errors="replace")
    with stream:
        rows = (line.rstrip("\n").partition("\t") for line in stream)
        data = {key: value for key, sep, value in rows if sep}
    print(json.dumps(dict(data, run=name, archived=path.parent.parent.name == "history")))
PY
}

# A failed preflight can exit from inside a plug-in. Never persist its raw output.
preflight_failed() {
  local dir msg="preflight stopped at $preflight_step. Run ticket-to-pr doctor in $repo"
  # Every record first, then the words: the terminal may be gone (records_interrupted).
  set +e; trap '' PIPE HUP
  for dir in "${queued[@]+"${queued[@]}"}"; do RUN_RECORD="$dir/status.tsv" ticket_end not-done "$msg" 2>/dev/null; done
  for dir in "${queued[@]+"${queued[@]}"}"; do say "NOT DONE $msg"; done
}

# records_interrupted: an interrupted run's tickets that had not ended say so in their records: the one it was
# on, and those whose turn never came (queued, main's; none in an attempt of best of N or --gate-only). Before
# anything is said: where the terminal is gone, bash 3.2 writes nothing more after the first line that fails.
# interrupted_say then says them.
INTERRUPTED=()
records_interrupted() {
  local dir msg
  for dir in "${queued[@]+"${queued[@]}"}"; do
    [ -f "$dir/status.tsv" ] && [ -z "$(record_get "$dir/status.tsv" state)" ] || continue
    msg="$(record_get "$dir/status.tsv" id): the run was interrupted"
    if [ "$dir" = "${queued_run:-}" ]; then msg="$msg (Ctrl-C, a closed terminal or kill). Its folder: $dir"   # run_tickets's current one
    else msg="$msg before this ticket's turn"; fi
    RUN_RECORD="$dir/status.tsv" ticket_end interrupted "$msg" 2>/dev/null
    INTERRUPTED+=("$msg")
  done
}
interrupted_say() { local m; for m in "${INTERRUPTED[@]+"${INTERRUPTED[@]}"}"; do say "INTERRUPTED $m"; done; }

run_stamp() {
  if [ -n "${queued_run:-}" ]; then
    local name="${queued_run##*/}"
    printf '%s' "${name%-"$1"}"
  else printf '%s-%s' "$(date +%Y%m%d-%H%M%S)" "$$$RANDOM"; fi
}
