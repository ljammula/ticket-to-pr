#!/usr/bin/env bash
# A GitHub issue as a ticket (ticket-to-pr --issue <N>): written once to backlog/T-GH<N>.md, then a ticket like
# any other: planned, built, revised and closed ("Closes #N") the usual way. Never committed or overwritten.
# Anyone can open an issue on a public repo, and the agent runs unattended: only the issue of someone who can
# write to the repo (plan_writers, plan.sh) becomes "status: ready". Any other is a draft for a person to read.
# Sourced by run.sh, never run.

# shellcheck disable=SC2034  # main's (run.sh)
ISSUE=""   # --issue's number

# issue_text <repo> <N> <status>: the issue as a ticket file. No line of its text can pass for a ticket's field
# (field reads the first "plan:", "size:" or "status:" at a line's start, anywhere in the file), and none for a
# "fixes #7" of the ticket's own (closes): the merge closes this issue only. Its comments are not in it.
issue_text() {
  (cd "$1" && gh issue view "$2" --json number,title,body --jq '
    def plain: gsub("\r"; "") | gsub("(?<k>\\b(close[sd]?|fix(e[sd])?|resolve[sd]?)):?[ \t]+(?<r>#[0-9]|https?://|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#)"; "\(.k) issue \(.r)"; "i");
    "---\nid: T-GH\(.number)\ntitle: \(.title | plain | gsub("[\n\t]"; " "))\nstatus: '"$3"'\n---\n\n"
    + ((.body // "") | plain | split("\n") | map(sub("^(?<k>[A-Za-z_-]+:)"; " \(.k)")) | join("\n"))
    + "\n\nCloses #\(.number)"') | term_text
}

# issue_ticket <repo> <N>: prints the issue's ticket file, made when backlog/ has none. Fails, saying why, when
# the issue cannot be read, is closed or a PR, or when a person has to read its ticket first.
issue_ticket() {
  local repo="$1" n="$2" f="$1/backlog/T-GH$2.md" state url login name text status=ready
  if [ -e "$f" ] || [ -L "$f" ]; then say "issue #$n: its ticket is there already, used as it is: $f"; printf '%s\n' "$f"; return; fi
  if ! { name="$(cd "$repo" && gh repo view --json nameWithOwner --jq .nameWithOwner)" &&
    IFS=$'\t' read -r state url login < <(cd "$repo" && gh issue view "$n" --json state,url,author --jq '[.state, .url, (.author.login // "" | if . == "" then "-" else . end)] | @tsv'); }; then
    say "error: could not read issue #$n with gh"; return 1; fi
  case "$url" in */issues/"$n") ;; *) say "error: #$n is no issue: $url"; return 1 ;; esac
  [ "$state" = OPEN ] || { say "error: issue #$n is closed"; return 1; }
  [ -n "$(plan_writers "$name" "$login")" ] || status=draft
  if ! { text="$(issue_text "$repo" "$n" "$status")" && mkdir -p "$repo/backlog" && printf '%s\n' "$text" > "$f"; }; then
    say "error: could not write issue #$n to $f"; return 1; fi
  if [ "$status" = draft ]; then
    say "issue #$n is by $login, who cannot write to this repo: read $f, set status: ready if the agent may work it, then: $(runner_cmd) T-GH$n"; return 1
  fi
  say "issue #$n: its ticket is $f"; printf '%s\n' "$f"
}
