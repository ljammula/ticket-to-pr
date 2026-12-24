#!/usr/bin/env bash
# What became of each ticket, and ticket-to-pr status: the tickets on this machine that are running or
# wait for a person, over all repos. Sourced by run.sh, never run.
#
# A run's record is <run>/status.tsv, "key<TAB>value" rows; no box mounts it, so an agent cannot write it:
#   started, pid, process, repo, ticket, id, title   from run_record, when the run starts (process: when that
#                                           pid's process started, since a pid is used again once its run is gone)
#   state, message                          from ticket_end, when it ends
#   url                                     from record_pr: its PR, once it has one
#   conflict                                the files its PR conflicted with the default branch in when the run ended
#   settled                                 from status, once that PR is merged or closed: not asked about again
# A record with no state is a run in progress, or one that was killed. A new state needs a line in
# status_wait only when a person has something to do about it.

RUN_RECORD=""   # the current run's record

# run_record <run> <repo> <ticket>: start the run's record. An attempt of best of N is part of its run's.
run_record() {
  ! bo_own || return 0
  local id; id="$(field id "$3" | tr -cd '[:alnum:]-')"
  RUN_RECORD="$1/status.tsv"
  { record_row started "$(date +%s)"; record_row pid "$$"; record_row process "$(process_start "$$")"
    record_row repo "$2"; record_row ticket "$3"
    record_row id "${id:-$(basename "$3" .md | tr -cd '[:alnum:]-')}"; record_row title "$(field title "$3")"; } > "$RUN_RECORD"
}
record_row() { printf '%s\t%s\n' "$1" "$(printf '%s' "$2" | tr '\t\n' '  ')"; }
record_get() { awk -F'\t' -v k="$2" '$1 == k { v = $2 } END { print v }' "$1"; }   # record_get <record> <key>: its last value

# ticket_end <state> <message> [<PR url>]: how a ticket ended: its result line ("NOT DONE T-1 ...": the
# state in capitals, then the message) on the terminal, and the same in the run's record. Every end
# of a ticket goes through here. A run folder already removed keeps no record.
ticket_end() {
  say "$(printf '%s' "$1" | tr 'a-z-' 'A-Z ') $2"
  [ -f "$RUN_RECORD" ] || return 0
  { record_row state "$1"; record_row message "$2"; } >> "$RUN_RECORD"
  [ -z "${3:-}" ] || record_pr "$3"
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
  printf '%s min so far%s\n' "$(( ($(date +%s) - $(record_get "$1/status.tsv" started)) / 60 ))" "${log:+, now: tail -f $log}"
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
      if [ "$2" = stopped ]; then echo "stopped with no result (interrupted, killed or restarted). Work kept in $1"
      else echo "$(printf '%s' "$2" | tr - ' '): $(record_get "$rec" message)"; fi
      [ ! -s "$1/needs-human.md" ] || head -3 "$1/needs-human.md" ;;
  esac
}

# status_entry <run> <text>: a ticket's lines in the list.
status_entry() {
  local rec="$1/status.tsv"
  printf '  %s  %s  %s\n' "$(record_get "$rec" id)" "$(basename "$(record_get "$rec" repo)")" "$(record_get "$rec" title)"
  printf '%s\n' "$2" | sed 's/^/      /'
}

# sub_status: ticket-to-pr status: the last run of each ticket, newest first.
# Changes nothing but a record's settled row.
sub_status() {
  local run rec key state text seen=$'\n' running="" waiting=""
  while IFS= read -r run; do
    rec="$run/status.tsv"; [ -f "$rec" ] || continue
    key="$(record_get "$rec" ticket)"
    case "$seen" in *$'\n'"$key"$'\n'*) continue ;; esac
    seen="$seen$key"$'\n'
    state="$(record_get "$rec" state)"
    if [ -z "$state" ] && status_alive "$rec"; then
      running="$running$(status_entry "$run" "$(status_running "$run")")"$'\n'; continue
    fi
    text="$(status_wait "$run" "${state:-stopped}")"
    [ -z "$text" ] || waiting="$waiting$(status_entry "$run" "$text")"$'\n'
  done < <(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort -r)
  { [ -z "$running" ] || printf 'RUNNING\n%s\n' "$running"
    [ -z "$waiting" ] || printf 'NEEDS YOU\n%s\n' "$waiting"
    [ -n "$running$waiting" ] || echo "nothing is running and nothing waits for you"; } | term_text
}
