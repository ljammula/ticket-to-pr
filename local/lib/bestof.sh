#!/usr/bin/env bash
# Best of N (TP_BEST_OF=N, 2 to 5; 1, the default, is off): a ticket built N times at once, and only
# the attempt the runner's own checks pick is pushed. Sourced by run.sh; local only (on Actions each
# ticket is one agent job).
#
# Each attempt is a whole run of run.sh --no-pr in <run>/attempt-<k>/ (TP_ATTEMPT_DIR): its own clone,
# agent box, guard, gate with its one retry, red on base, caches and network, as a ticket alone gets.
# local/lib/bestof.py picks the attempt to ship, from what the runner checked (no hidden test, no
# model as judge): it ran to DONE; red on base red (failed on the base), then not judged, then green (passed on the base); more attempts made the same
# change; fewer guard warnings; the smaller change; the lower number. The rest are never pushed.
# A new plan is made once and waits for your review, whatever the ticket's plan mode (PLAN_WAIT):
# --approve builds it N times. A plan PR (--plan-pr) is built once, as without best of N.
#
# <run>/bestof.tsv: a row per attempt; <run>/cost.tsv: every attempt's sessions (a<k>:agent-1...) and
# a reviewed plan's once; <run>/result.tsv: the pick's rows (or the first attempt's, when none
# passed) with the whole run's time and spend and best_of rows. <run>/work is the pick's work folder.

BEST_OF="${TP_BEST_OF:-1}"
BO_PIDS=""
PLAN_WAIT=0

# bo_own: this run is one attempt of best of N. It leaves the plan's ledger and its built mark to
# best_of_ticket, which knows which attempt shipped.
bo_own() { [ -n "${TP_ATTEMPT_DIR:-}" ]; }

bo_check() {
  case "$BEST_OF" in 1|2|3|4|5) ;; *) die "TP_BEST_OF is 1 (off, the default) to 5, not '$BEST_OF'" ;; esac
}

# best_of_ticket <agent> <repo> <ticket> <open_pr>: work_ticket's place when TP_BEST_OF is 2 or more.
best_of_ticket() {
  local agent="$1" repo="$2" ticket="$3" open_pr="$4" bo stamp k p t0 win rc=0
  if [ "$PLAN_APPROVE" != 1 ] && { [ "${PLAN_TO_PR:-0}" = 1 ] || [ "$(plan_mode "$ticket")" != skip ]; }; then
    say "best of $BEST_OF: the plan first, once; it waits for your review, then --approve builds it $BEST_OF times"
    # shellcheck disable=SC2034  # plan_new (run.sh) reads it, within work_ticket
    local PLAN_WAIT=1
    work_ticket "$@" || rc=$?; return "$rc"
  fi
  stamp="$(run_stamp "$(ticket_slug "$ticket")")"; bo="$TP_HOME/runs/$stamp-$(ticket_slug "$ticket")"
  mkdir -p "$bo"; chmod 700 "$bo"; t0=$(date +%s)
  say "== $ticket ($agent, best of $BEST_OF at once) -> $bo"
  run_record "$bo" "$repo" "$ticket"
  for k in $(seq "$BEST_OF"); do bo_attempt "$bo" "$k" "$agent" "$repo" "$ticket" & BO_PIDS="$BO_PIDS $!"; done
  for p in $BO_PIDS; do wait "$p" || true; done
  BO_PIDS=""
  for k in $(seq "$BEST_OF"); do say "  attempt $k: $(bo_line "$bo/attempt-$k.log")"; done
  win="$(python3 "$HERE/lib/bestof.py" "$bo" "$BEST_OF")" || win=0
  case "$win" in [0-9]) ;; *) win=0 ;; esac
  SPEND_RUNS="${SPEND_RUNS:-}$bo"$'\n'
  bo_result "$bo" "$win" "$t0"
  bo_ship "$bo" "$win" "$agent" "$repo" "$ticket" "$open_pr" "$stamp"
}

# bo_attempt <run> <k> <agent> <repo> <ticket>: attempt k, run.sh --no-pr in <run>/attempt-<k>; its
# output in attempt-<k>.log and its exit status in attempt-<k>.status. Your settings (TP_MODEL and the
# rest) reach it through the environment; the base gate passed here first (a pass is remembered).
bo_attempt() {
  local a=(--agent "$3" --no-pr) st=0 tty=9
  [ "$PLAN_APPROVE" != 1 ] || a+=(--approve)
  { : >&9; } 2>/dev/null || tty=2   # TP_TTY_FD=7: where an attempt's wait for room is said (room_tty); its record is this run's
  TP_BEST_OF=1 TP_ATTEMPT_DIR="$1/attempt-$2" TP_BASE_GATE="$BASE_GATE" TP_WAIT_RECORD="$1/status.tsv" TP_TTY_FD=7 "$HERE/run.sh" "${a[@]}" "$4" "$5" \
    7>&"$tty" > "$1/attempt-$2.log" 2>&1 || st=$?
  echo "$st" > "$1/attempt-$2.status"
}

# bo_stop: an interrupted best of N stops its attempts; each takes down what it started (on_signal).
bo_stop() {
  local p
  for p in $BO_PIDS; do pkill -TERM -P "$p" 2>/dev/null || true; done
  for p in $BO_PIDS; do wait "$p" 2>/dev/null || true; done
  BO_PIDS=""
}

# bo_line <attempt log>: how the attempt ended, its last result line.
bo_line() {
  local l
  l="$(grep -E '^(DONE|NOT DONE|NO CHANGE|NEEDS HUMAN|PLAN|BASE GATE FAILED|error:)' "$1" 2>/dev/null | tail -1 | term_text | cut -c1-240)" || l=""
  printf '%s' "${l:-ended without a result line: see $1}"
}

# bo_result <run> <pick> <t0>: <run>/cost.tsv and result.tsv (above); the pick's work folder linked
# and its logs copied in, so eval/score.sh and eval/compare.py read the run as they read any other.
bo_result() {
  local bo="$1" w="$2" src secs f
  secs=$(( $(date +%s) - $3 ))
  [ ! -f "$bo/cost.sessions" ] || spend_keep "$bo/cost.tsv" "$bo/cost.sessions"; rm -f "$bo/cost.sessions"
  src="$bo/attempt-$([ "$w" != 0 ] && echo "$w" || echo 1)"
  {
    if [ -s "$src/result.tsv" ]; then awk -F'\t' '$1 !~ /^(minutes|seconds|cost_usd|tokens_.*|cost_sessions)$/' "$src/result.tsv"
    else printf 'result\tfail:none\n'; fi
    printf 'minutes\t%s\nseconds\t%s\n' "$(( (secs + 59) / 60 ))" "$secs"
    [ ! -f "$bo/cost.tsv" ] || spend_rows "$bo/cost.tsv"
    printf 'best_of\t%s\nbest_of_passed\t%s\nbest_of_pick\t%s\n' "$BEST_OF" "$(bo_passed "$bo")" "$w"
  } > "$bo/result.tsv"
  if [ -f "$RUN_RECORD" ]; then
    awk -F'\t' '$1 ~ /^(base|gate_ok|red_policy|red_on_base|red_proof|best_of_pick|commit)$/' "$bo/result.tsv" >> "$RUN_RECORD"
  fi
  [ "$w" != 0 ] || return 0
  ln -s "attempt-$w/work" "$bo/work"
  for f in "$src"/summary.md "$src"/guard-*.log "$src"/agent-*.log; do [ ! -f "$f" ] || cp -p "$f" "$bo/"; done
}

# bo_passed <run>: how many attempts ran to DONE (bestof.tsv).
bo_passed() { awk -F'\t' 'NR > 1 && $2 == 0 && ($3 == "pass" || $3 == "warn")' "$1/bestof.tsv" 2>/dev/null | wc -l | tr -d ' '; }

# bo_ship <run> <pick> <agent> <repo> <ticket> <open_pr> <stamp>: push the pick and open its draft PR as
# work_ticket's step 6 does, hooks off (the attempt checked its change and body for the agent's
# credential before it said DONE); or say that none passed.
bo_ship() {
  local bo="$1" w="$2" agent="$3" repo="$4" ticket="$5" open_pr="$6" tid title work default url mins spend branch conflicts
  tid="$(awk -F'\t' '$1 == "ticket" { print $2; exit }' "$bo/result.tsv")"; tid="${tid:-$(basename "$ticket" .md)}"
  mins="$(awk -F'\t' '$1 == "minutes" { print $2; exit }' "$bo/result.tsv")"
  spend="$([ ! -f "$bo/cost.tsv" ] || spend_text "$bo/cost.tsv")"
  if [ "$w" = 0 ]; then
    [ "$PLAN_APPROVE" != 1 ] || plan_ledger "$bo" "$repo/$PLANS/$tid"   # a rerun's spend starts from all of it
    ticket_end not-done "$tid after $mins min: none of the $BEST_OF attempts passed (each one's end above; $bo/bestof.tsv)${spend:+. Model spend, every attempt: $spend}. Work kept in $bo"
    return 1
  fi
  work="$bo/attempt-$w/work"; title="$(field title "$ticket")"; title="${title:-$(basename "$ticket" .md)}"
  # The default branch may have moved while the attempts ran.
  conflicts=""
  if [ "$open_pr" = 1 ]; then
    default="$(base_branch "$repo")"
    conflicts="$(pr_conflicts "$work" HEAD "$default")"
  fi
  bo_body "$bo" "$w" "$open_pr" "$spend"
  say "best of $BEST_OF: attempt $w picked ($bo/bestof.tsv)${spend:+; model spend, every attempt: $spend}"
  if [ "$open_pr" != 1 ]; then
    bo_built "$bo" "$w" "$repo" "$tid" "commit in $work (--no-pr)"
    ticket_end "done" "$tid in ${mins} min (no PR: --no-pr): attempt $w of $BEST_OF. Commit in $work, body $bo/body.md"
    return 0
  fi
  branch="ticket/$(ticket_slug "$ticket")-$agent-$7"
  publish_claim "$bo" || return 1
  git -C "$work" -c core.hooksPath=/dev/null push -q origin "HEAD:refs/heads/$branch" 2>"$bo/push.log" \
    || { term_text < "$bo/push.log" >&2; ticket_end not-done "$tid: push failed. Commit kept in $work"; return 1; }
  url="$(publish_pr "$bo" "$work" "$default" "$branch" "$tid: $title" "$bo/body.md")" || return 1
  bo_built "$bo" "$w" "$repo" "$tid" "$url"
  ticket_end "done" "$tid in ${mins} min: $url$(pr_state "$url")$(conflict_note)" "$url"
  # shellcheck disable=SC2154  # run_one holds the ticket lock
  rm -f "$claim"
  conflict_record
  echo "$url"
}

# bo_body <run> <pick> <open_pr> <spend>: <run>/body.md, the pick's PR body, which says it is one of N.
bo_body() {
  local pick="$1/attempt-$2" lines=1
  { [ "$3" != 1 ] || pr_draft_note   # the attempt ran with --no-pr, so its body has no draft note
    if [ -n "${conflicts:-}" ]; then
      # The attempt opens with Read first, or one line when no review ran.
      [ ! -s "$pick/read-first.md" ] || lines="$(awk 'END {print NR}' "$pick/read-first.md")"
      head -n "$lines" "$pick/body.md"; echo; conflict_warn; echo
      tail -n "+$((lines + 1))" "$pick/body.md"
    else
      cat "$pick/body.md"
    fi
    echo
    echo "Best of $BEST_OF (\`TP_BEST_OF\`): $(bo_passed "$1") of $BEST_OF attempts passed the gate. This is attempt $2, picked by red on base, then how many attempts made the same change, ${REVIEW_AGENT:+then fewer cross-model review findings, }then fewer guard warnings, then the smaller change; the others were not pushed (\`runs/$(basename "$1")/bestof.tsv\`).${4:+ Model spend, every attempt: $4.}"
  } > "$1/body.md.n" && mv "$1/body.md.n" "$1/body.md"
}

# bo_built <run> <pick> <repo> <tid> <where>: a reviewed plan's built mark (plan_built), from the pick.
bo_built() {
  [ "$PLAN_APPROVE" = 1 ] || return 0
  plan_built "$1/attempt-$2/work" "$(plan_dir "$4")" "$3/$PLANS/$4" "$5" "$1/cost.tsv"
}
