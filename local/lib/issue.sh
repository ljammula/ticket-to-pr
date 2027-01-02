#!/usr/bin/env bash
# A GitHub issue as a ticket (ticket-to-pr --issue <N>): written once to backlog/T-GH<N>.md, then a ticket like
# any other: planned, built, revised and closed ("Closes #N") the usual way. Never committed or overwritten.
# Anyone can open an issue on a public repo, and the agent runs unattended: only the issue of someone who can
# write to the repo (plan_writers, plan.sh) becomes "status: ready". Any other is a draft for a person to read.
# Sourced by run.sh, never run.

# shellcheck disable=SC2034  # main's (run.sh)
ISSUE=""   # --issue's number

# issue_text <repo> <N> <status>: the issue as a ticket file. No line of its text can pass for a ticket's field
# (the runner reads "plan:", "size:" or "status:" at a line's start, anywhere in the file), and none for a "fixes #7"
# of the ticket's own (closes). What a reader does not see goes first (term_text's list; soft hyphens, zero-width
# spaces, tag characters): nothing is taken out after a line was judged. An @ in the title, which the commit and the
# PR carry, gets a zero-width space (as quiet_refs does): no mention. The issue's comments are not in it.
# GitHub writes an issue form's labels as "### ": those that are sections of a ticket (TEMPLATE.md) become "## ", which
# is how outcome and ticket.yml find them.
issue_text() {
  (cd "$1" && gh issue view "$2" --json number,title,body --jq '
    def plain: gsub("[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2060-\u2069\u00ad\u200b\ufeff\udb40\udc00-\udb40\udc7f]"; "")
      | gsub("(?<k>\\b(close[sd]?|fix(e[sd])?|resolve[sd]?)):?[ \t]+(?<r>#[0-9]|gh-[0-9]|https?://|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#)"; "\(.k) issue \(.r)"; "i");
    "---\nid: T-GH\(.number)\ntitle: \(.title | gsub("[\n\t]"; " ") | plain | gsub("@"; "@\u200b"))\nstatus: '"$3"'\n---\n\n"
    + ((.body // "") | plain | split("\n") | map(sub("^(?<k>(id|title|type|status|plan|size)[ \t]*:)"; " \(.k)"; "i")
        | sub("^### (?<h>Context|Acceptance criteria|How we.ll know it worked|Out of scope)[ \t]*$"; "## \(.h)")) | join("\n"))
    + "\n\nCloses #\(.number)"')
}

# issue_ticket <repo> <N>: the issue's ticket file, made when backlog/ has none (no <N>: nothing to do). Fails, saying why, when the issue
# cannot be read, is closed or a PR, or when a person has to read its ticket first.
issue_ticket() {
  local repo="$1" n="$2" f state url login name text tmp writer status=ready
  [ -n "$n" ] || return 0
  for f in "$1/backlog/T-GH$2"-*.md "$1/backlog/T-GH$2.md"; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ "$(field status "$f")" != draft ] || { say "issue #$n: its ticket is a draft: read $f, and set status: ready if the agent may work it"; return 1; }
    say "issue #$n: its ticket is there already, used as it is: $f"; return
  done
  if ! { name="$(cd "$repo" && gh repo view --json nameWithOwner --jq .nameWithOwner)" &&
    IFS=$'\t' read -r state url login < <(cd "$repo" && gh issue view "$n" --json state,url,author --jq '[.state, .url, (.author.login // "" | if . == "" then "-" else . end)] | @tsv'); }; then
    say "error: could not read issue #$n with gh"; return 1; fi
  case "$url" in */"$name/issues/$n") ;; *) say "error: #$n is no issue of $name: $url"; return 1 ;; esac
  [ "$state" = OPEN ] || { say "error: issue #$n is closed"; return 1; }
  writer="$(plan_writers "$name" "$login")" || { say "error: could not check whether $login can write to $name"; return 1; }
  [ -n "$writer" ] || status=draft
  # The whole file or none, and never over one made meanwhile (ln).
  if ! { text="$(issue_text "$repo" "$n" "$status")" && mkdir -p "$repo/backlog" && tmp="$(mktemp "$repo/backlog/.T-GH$n.XXXXXX")" &&
    printf '%s\n' "$text" > "$tmp" && ln "$tmp" "$f"; }; then
    rm -f "${tmp:-}"; say "error: could not write issue #$n to $f"; return 1; fi
  chmod 644 "$f"; rm -f "$tmp"
  if [ "$status" = draft ]; then
    say "issue #$n is by $login, who cannot write to this repo: read $f, set status: ready if the agent may work it, then: $(runner_cmd) T-GH$n"; return 1
  fi
  say "issue #$n: its ticket is $f"
}

# ticket_quote <ticket> <file>: the ticket's text in <file> for a PR body: as it is, or, for a ticket made from an
# issue, as inert text (prbody.sh): no mention, closing keyword or HTML of the issue's author. Its first 8,000 bytes:
# inert text can be twice as long, a PR body holds this and the outcome, and GitHub takes 65,536 characters.
ticket_quote() {
  case "$(field id "$1")" in T-GH*) ;; *) cat "$2"; return ;; esac
  local t; t="$(mktemp)"
  head -c 8000 "$2" | iconv -c -f utf-8 -t utf-8 > "$t" || true
  inert "$t"; [ "$(wc -c < "$2")" -le 8000 ] || echo "(Cut: the whole text is in the issue.)"
  rm -f "$t"
}
