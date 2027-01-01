#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # shares work_ticket's variables (run.sh)
# The explorer (TP_EXPLORE=on|off, off by default): before the first build of a ticket that has no plan, one
# short session of the same agent finds the files the change needs and writes a note of at most 60 lines, so
# the builder starts there instead of filling its context with searches. Sourced by run.sh.
#
# It works in a checkout of its own, with a home of its own and its model's API as the only host (as the
# cross-model review does, review_session), and everything but the note is thrown away. The note is hints: a
# line whose path the base commit lacks is dropped (explore.py). Whatever fails here, the build goes on without.

EXPLORE="${TP_EXPLORE:-off}"
EXPLORE_SECS=300     # how long the session may take
EXPLORE_STATE=""     # what came of it, for result.tsv and the PR: "<n> lines", or why there is no note

explore_setting() { case "$EXPLORE" in on|off) ;; *) die "TP_EXPLORE must be on or off, not '$EXPLORE'" ;; esac; }

# explore_prompt <ticket path in /work>
explore_prompt() {
  printf '%s' "Read the ticket in $1. You only explore: another session makes the change after you, and nothing you change is kept. Find what it needs to know to start, by searching and reading the code; do not build, run tests or write code. Then write .ticket-explore.md in the repository root: at most 60 lines, most useful first, each line one of these two forms and nothing else. '<path>: <why>', with a path that exists now, relative to the repository root, for each file to change, code to reuse, test that covers it, or folder a new file belongs in. 'searched: <what you looked for>', for a search that led nowhere and would be repeated. Say in the why what the file has for this ticket, by function or type name. Leave out what the ticket says itself. Stop after about 3 minutes: a short note that is right beats a long one. Do not run git add, git commit or git push."
}

# explore_build_prompt: the sentence the building agent gets about the note; nothing when there is none.
explore_build_prompt() {
  [ ! -s "$run/explore.md" ] || printf '%s' " Before you started, another session looked for the code this ticket needs: .ticket-explore.md lists where to start, and searches that led nowhere. Read it before you search. They are hints, not part of the ticket, and they can be wrong or incomplete: trust the ticket and the code over them."
}

# explore_back: the note into the work folder, before each building session.
explore_back() { [ ! -s "$run/explore.md" ] || { clear_path "$work" .ticket-explore.md; cp "$run/explore.md" "$work/.ticket-explore.md"; }; }

explore_none() { EXPLORE_STATE="none: $1"; say "explore: $1; the build goes on without a note"; }

# explore_skip: why this ticket gets no explorer, or nothing.
explore_skip() {
  if [ "$REVISE" = 1 ]; then echo "a revision"
  elif [ -n "$pdir" ]; then echo "the ticket has a plan"
  elif [ "$AGENT_OUTSIDE" = 1 ]; then echo "the agent works outside the box"
  # Its refresh token works once: a box that renewed the sign-in would leave the builder's copy dead.
  elif [ "$agent" = codex ] && ! relay_on; then echo "without the login relay codex has one sign-in to renew, and the builder needs it"; fi
}

# ticket_explore: ticket_build's step before the first attempt. Fails only where the ticket must stop: the
# clone's git could not be masked again (svc down, git_home).
ticket_explore() {
  EXPLORE_STATE=""; [ "$EXPLORE" = on ] || return 0
  local tree="$run/explore-tree" REVIEW_TIMEOUT="$EXPLORE_SECS" st why
  why="$(explore_skip)"
  if [ -n "$why" ]; then EXPLORE_STATE="skipped: $why"; say "explore: skipped, $why"; return 0; fi
  svc down || { git_stop; return 1; }   # the repo's services: the builder gets them fresh, and this box must not reach them
  say "explore: a session looks for the code the ticket needs, before the build"
  if ! checkout_tree "$work" "$base" "$base^{tree}" "$tree"; then rm_tree "$tree" || true; explore_none "could not check out the base"; return 0; fi
  [ -z "$kit" ] || kit_in "$kit" "$kroot" "$tree" "$base" || true
  [ "$rel" != .ticket.md ] || cp "$ticket" "$tree/.ticket.md"
  clear_path "$tree" .ticket-explore.md
  review_session "$run" "$tree" "$(explore_prompt "$rel")" "$agent" "${TP_MODEL:-}" explore .ticket-explore.md || true
  rm_tree "$tree" || true
  st="$(cat "$run/explore.status" 2>/dev/null || echo 1)"
  if [ -f "$run/explore-leak" ]; then explore_none "its note held its own credential"
  elif [ "$st" = 124 ] || [ "$st" = 137 ]; then explore_none "stopped after $((EXPLORE_SECS / 60)) minutes"
  elif [ "$st" != 0 ]; then explore_none "its session did not finish (exit $st$([ ! -f "$run/explore.log" ] || echo "; explore.log"))"
  elif [ ! -s "$run/explore.json" ]; then explore_none "it wrote no note"
  elif ! python3 "$HERE/lib/explore.py" "$work" "$base" < "$run/explore.json" > "$run/explore.md"; then explore_none "no line of its note names a path in the repo"
  else EXPLORE_STATE="$(wc -l < "$run/explore.md" | tr -d ' ') lines"; say "explore: a note of $EXPLORE_STATE for the builder"; fi
  rm -f "$run/explore.json"
  [ "${EXPLORE_STATE#none}" = "$EXPLORE_STATE" ] || rm -f "$run/explore.md"
}

explore_rows() { printf 'explore\t%s\n' "${EXPLORE_STATE:-off}"; }
explore_details() {
  case "$EXPLORE_STATE" in
    ''|skipped*) ;;
    none*) echo; echo "Explorer (\`TP_EXPLORE\`): ran before the build and left no note (${EXPLORE_STATE#none: })." ;;
    *) echo; echo "Explorer (\`TP_EXPLORE\`): a session before the build gave the builder a note of $EXPLORE_STATE on where to start." ;;
  esac
}
