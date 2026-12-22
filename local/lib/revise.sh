#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # work_ticket's locals (run.sh), which a helper shares in bash
# Revising a ticket's PR (ticket-to-pr --revise <ticket>): a person reviewed the PR and commented; the
# agent gets the comments and the PR's code, and what it changes goes through the same box, guard, gate
# and checks as a first build, over the whole PR, then onto the PR's branch as one more commit.
# Only comments from people who can write to the repo reach the agent (pr_comments, plan.sh), each once:
# the runner's reply on the PR names the newest it has read (plan_seen).
# Sourced by run.sh, never run.

REVISE=0   # 1: --revise

# code_prs <work> <slug>: the ticket's open PRs that carry code, one a line: number, url, branch. By the
# branch names the runner gives them: ticket/<slug>-<agent>-<stamp>, or the plan PR's once it is built.
code_prs() {
  (cd "$1" && gh pr list --state open --limit 500 --json number,url,headRefName,title,isCrossRepository --jq ".[]
    | select((.isCrossRepository | not) and (.title | startswith(\"Plan: \") | not))
    | select(.headRefName | test(\"^ticket/$2-(plan|[a-z0-9]+-[0-9]{8}-[0-9]{6}-[0-9]+)\$\"))
    | [.number, .url, .headRefName] | @tsv")
}

# ticket_revise: ticket_plan's place in work_ticket: the ticket's PR checked out, its new comments in
# .ticket-plan-feedback.md for the build, and ppr, purl and pbranch set, so ticket_publish updates that PR.
ticket_revise() {
  local prs n
  prs="$(code_prs "$work" "$slug")" || { end_run; ticket_end not-done "$tid: could not list the repo's open PRs"; return 1; }
  n="$(printf '%s\n' "$prs" | grep -c . || true)"
  if [ "$n" != 1 ]; then
    end_run; ticket_end not-done "$tid: --revise takes one open PR of the ticket, and it has $n$([ "$n" = 0 ] || printf ' (close all but one): %s' "$(printf '%s\n' "$prs" | cut -f2 | paste -sd' ' -)")"; return 1
  fi
  IFS=$'\t' read -r ppr purl pbranch <<< "$prs"
  record_pr "$purl"
  REPRO_ON=off   # its tests are written before a first build
  { git -C "$work" fetch -q origin "+refs/heads/$pbranch:refs/tp/pr" &&
    git -C "$work" checkout -q --detach refs/tp/pr &&
    base="$(git -C "$work" merge-base refs/tp/pr "origin/$default")"; } \
    || { end_run; ticket_end not-done "$tid: could not fetch $pbranch"; return 1; }
  # A ticket committed after the PR was opened is not in its base: the agent gets yours, as one never committed.
  if [ -n "$in_repo" ] && ! git -C "$work" cat-file -e "$base:$in_repo" 2>/dev/null; then
    clear_path "$work" .ticket.md; cp "$ticket" "$work/.ticket.md"; rel=.ticket.md in_repo=""
  fi
  {
    # The ticket as the base has it: the runner itself set it to in-review in the PR (ticket_publish does so
    # again), and the guard lets no change under backlog/ through.
    { [ -z "$in_repo" ] || git -C "$work" checkout -q "$base" -- "$in_repo"; } &&
    built_on="$(git -C "$work" write-tree)"; } \
    || { end_run; ticket_end not-done "$tid: could not take the ticket's own file back to its base"; return 1; }
  pr_comments "$work" "$ppr" \
    || { end_run; ticket_end not-done "$tid: could not read the comments on $purl"; return 1; }
  if [ ! -s "$work/.ticket-plan-feedback.md" ]; then
    end_run; ticket_end no-comments "$tid: $purl has no new comment from someone who can write to the repo"; return 1
  fi
  cp "$work/.ticket-plan-feedback.md" "$run/feedback.md"
  say "revising $purl from its comments ($run/feedback.md)"
}

# revise_prompt_part: added to the build prompt.
revise_prompt_part() {
  [ "$REVISE" = 1 ] || return 0
  printf '%s' " This ticket was already built: its change is in the working tree (the commits since $base), and a person reviewed it. Their comments are in .ticket-plan-feedback.md. Do what each comment asks, with a test where it changes behavior, and change nothing else. Where a comment asks a question, or is wrong, answer it instead of changing code. In .ticket-summary.md say, for each comment, what you did or your answer."
}

# revise_answer: a revision whose comments needed no change of code: the agent's answer on the PR ends it.
revise_answer() {
  revise_reply || return 1
  ticket_end answered "$tid after ${mins} min: the comments needed no change of code; the agent's answer is on $purl"
}

# revise_reply: what the agent did for the comments, or its answer, on the PR, marked with when they were read.
revise_reply() {
  { echo "<!-- ticket-to-pr seen=$seen -->"
    if [ "$why" = no-change ]; then echo "Read the comments; the code did not change."
    else echo "Revised from the comments since the last version. The guard and the gate passed on the whole change."; fi
    # GitHub takes 65,536 characters; a reply it refuses would leave the comments unread.
    echo; [ ! -s "$run/summary.md" ] || { head -c 20000 "$run/summary.md" | iconv -c -f utf-8 -t utf-8 > "$run/reply.md"; inert "$run/reply.md"; }; } > "$run/comment.md"
  if leak_stop "$run/comment.md"; then return 1; fi
  (cd "$work" && gh pr comment "$ppr" --body-file "$run/comment.md" >/dev/null) \
    || say "TP-NOTE: could not reply on $purl; the next --revise will read the same comments again"
}
