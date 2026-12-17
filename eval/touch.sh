#!/usr/bin/env bash
# Human minutes per merged PR (tracked, not a pass bar): one row per human touch on a ticket.
#
#   eval/touch.sh <arm> <task-or-PR> <type> <minutes> [note]   type: ticket|plan|steer|review|fix
#   eval/touch.sh <arm> <task-or-PR> merged yes|no              merged or not (the latest row counts)
#   eval/touch.sh --from-gh <owner/repo> <PR> [arm]             PR comments `t <type> <minutes> [note]`
#
# Rows go to $EVAL_TOUCHES, default $TP_HOME/touches.tsv ($TP_HOME default ~/.cache/ticket-to-pr):
# time, arm, task, type, minutes, note, tab-separated; control characters and bidi marks dropped. A PR's
# URL is logged as <owner/repo>#<n>. --from-gh (arm default factory, task <owner/repo>#<PR>) logs each
# comment line `t <type> <minutes>` written by an owner, member or collaborator (not a bot), in the PR's
# conversation or a review's summary, outside code fences and never from the runner's own comments; a
# rerun makes that arm's rows for the PR match the comments as they are now (an edit replaces, a delete
# drops). Once the PR is closed it adds its merged state. eval/compare.py prints the minutes per arm.
set -euo pipefail
# shellcheck source=local/lib/box.sh
. "$(cd "$(dirname "$0")/.." && pwd)/local/lib/box.sh"   # term_text
log="${EVAL_TOUCHES:-${TP_HOME:-$HOME/.cache/ticket-to-pr}/touches.tsv}"
usage() { sed -n '4,6s/^#   /usage: /p' "$0" >&2; exit 2; }
die() { echo "touch: $*" >&2; exit 2; }
MIN_RE='^([0-9]+\.?[0-9]*|\.[0-9]+)$'
TYPE_RE='^(ticket|plan|steer|review|fix)$'
# A comment line: t <type> <minutes> [note]
GH_RE='^[[:space:]]*t[[:space:]]+(ticket|plan|steer|review|fix)[[:space:]]+([0-9]+\.?[0-9]*|\.[0-9]+)([[:space:]]+(.*[^[:space:]]))?[[:space:]]*$'
MARK='<!-- ticket-to-pr'   # local/lib/plan.sh's PLAN_MARK: run.sh's and live.sh's comments start with it
PR_URL_RE='^https?://(www\.)?github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([1-9][0-9]*)([/?#].*)?$'
PR_ID_RE='^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#([1-9][0-9]*)$'

word() { case "$1" in ''|*[[:space:]]*) return 1 ;; esac; }   # one word: no space, tab or newline
positive() { [[ "$1" =~ $MIN_RE ]] && awk -v m="$1" 'BEGIN { exit !(m > 0) }'; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# pr_id <task>: a PR's URL or <owner/repo>#<n> as owner/repo#n in lower case (GitHub ignores the case
# of names), so one PR logged both ways is one task; anything else as it is.
pr_id() {
  local r n
  if [[ "$1" =~ $PR_URL_RE ]]; then r="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"
  elif [[ "$1" =~ $PR_ID_RE ]]; then r="${BASH_REMATCH[1]}"; n="${BASH_REMATCH[2]}"
  else printf '%s' "$1"; return 0; fi
  printf '%s#%s' "$(printf '%s' "$r" | tr '[:upper:]' '[:lower:]')" "$n"
}
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" | term_text; }   # no escape, C1 or bidi mark reaches the log
header() { [ -s "$log" ] || { mkdir -p "$(dirname "$log")"; printf 'time\tarm\ttask\ttype\tminutes\tnote\n' > "$log"; }; }
add() { header; row "$@" >> "$log"; }   # add <time> <arm> <task> <type> <minutes> <note>
merged_now() {   # the latest merged row's yes|no for <arm> <task>, or nothing
  [ -s "$log" ] || return 0
  awk -F'\t' -v a="$1" -v t="$2" '$2 == a && $3 == t && $4 == "merged" { split($6, w, " "); m = w[1] } END { print m }' "$log"
}

if [ "${1:-}" = --from-gh ]; then
  repo="${2:-}"; pr="${3:-}"; arm="${4:-factory}"
  [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "'$repo' is not <owner>/<repo>"
  [[ "$pr" =~ ^[1-9][0-9]*$ ]] || die "'$pr' is not a PR number"
  word "$arm" || die "the arm is one word"
  command -v gh >/dev/null || die "gh is not installed"
  task="$(pr_id "$repo#$pr")"
  # Each comment and review summary, one line of its body per row: key, time, login, line. Only
  # people with a role on the repo count (anyone can comment on a public PR), never a bot, nor the
  # runner's own comments (the dev's gh posts them, with an agent's plan or a PR's test log inside),
  # nor a line in a code fence (quoted output, not a touch). A fence closes only on its own kind and
  # length, as GitHub renders it.
  # shellcheck disable=SC2016  # jq's variables, not the shell's
  jqs='.[] | select((.author_association // "") | test("^(OWNER|MEMBER|COLLABORATOR)$"))
       | select((.user.type // "") != "Bot")
       | select(.body // "" | sub("^\\s+"; "") | startswith($mark) | not)
       | . as $c | [(.body // "" | split("\n"))[] | sub("\r$"; "")] as $ls
       | foreach range(0; $ls | length) as $i ({open: null, out: false};
           ($ls[$i] | capture("^ {0,3}(?<f>```+|~~~+)(?<r>.*)$") // null) as $m
           | if .open == null then
               if $m != null and ($m.f[0:1] == "~" or ($m.r | contains("`") | not)) then .open = $m.f | .out = false
               else .out = true end
             else .out = false
               | if $m != null and $m.f[0:1] == .open[0:1] and ($m.f | length) >= (.open | length) and ($m.r | test("^\\s*$"))
                 then .open = null else . end
             end;
           if .out then ["\($k)\($c.id).\($i)", ($c.created_at // $c.submitted_at // "-"), ($c.user.login // "?"), $ls[$i]] else empty end)
       | @tsv'
  comments="$(gh api --paginate "repos/$repo/issues/$pr/comments")" || die "gh api could not read $task's comments"
  reviews="$(gh api --paginate "repos/$repo/pulls/$pr/reviews")" || die "gh api could not read $task's reviews"
  state="$(gh api "repos/$repo/pulls/$pr" | jq -r '"\(.merged):\(.state // "")"')" || die "gh api could not read $task"
  lines="$( { jq -r --arg k c --arg mark "$MARK" "$jqs" <<<"$comments"; jq -r --arg k r --arg mark "$MARK" "$jqs" <<<"$reviews"; } )" \
    || die "unexpected gh api output for $task"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  : > "$tmp/want"
  while IFS=$'\t' read -r key at login line; do
    [[ "$line" =~ $GH_RE ]] || continue
    type="${BASH_REMATCH[1]}"; mins="${BASH_REMATCH[2]}"; note="${BASH_REMATCH[4]}"
    positive "$mins" || { echo "touch: skipped $key: $mins is not a positive number of minutes" >&2; continue; }
    row "$at" "$arm" "$task" "$type" "$mins" "gh:$key @$login${note:+ $(printf '%s' "$note" | tr '\t' ' ')}" >> "$tmp/want"
  done <<<"$lines"
  # This arm's rows from this PR's comments become the comments' rows now (key: arm, PR, comment id
  # and line): a rerun adds nothing twice, an edited comment's rows are replaced, a deleted one's go.
  : > "$tmp/have"
  [ ! -s "$log" ] || awk -F'\t' -v a="$arm" -v t="$task" '$2 == a && $3 == t && $6 ~ /^gh:/' "$log" > "$tmp/have"
  LC_ALL=C sort -o "$tmp/want" "$tmp/want"; LC_ALL=C sort -o "$tmp/have" "$tmp/have"
  new="$(LC_ALL=C comm -13 "$tmp/have" "$tmp/want" | wc -l | tr -d ' ')"
  gone="$(LC_ALL=C comm -23 "$tmp/have" "$tmp/want" | wc -l | tr -d ' ')"
  if [ "$new" != 0 ] || [ "$gone" != 0 ]; then
    header; next="$(mktemp "$log.XXXXXX")"
    awk -F'\t' -v a="$arm" -v t="$task" '!(NR > 1 && $2 == a && $3 == t && $6 ~ /^gh:/)' "$log" > "$next"
    cat "$tmp/want" >> "$next"; mv "$next" "$log"
  fi
  # A merged row only once the PR is closed: an open PR is not settled.
  case "$state" in true:*) m=yes ;; false:closed) m=no ;; false:open) m="" ;; *) die "gh api gave no merged state for $task" ;; esac
  [ -z "$m" ] || [ "$(merged_now "$arm" "$task")" = "$m" ] || add "$(now)" "$arm" "$task" merged - "$m"
  echo "touch: $task ($arm): $(wc -l < "$tmp/want" | tr -d ' ') touch(es) from comments, $new new, $gone dropped (edited or deleted); $([ -n "$m" ] && echo "merged $m" || echo "open: no merged row yet"); log $log"
  exit 0
fi

[ $# -ge 3 ] || usage
arm="$1"; task="$(pr_id "$2")"; type="$3"
word "$arm" || die "the arm is one word (factory, bare, interactive...), got '$arm'"
word "$task" || die "the task or PR is one word (an id, a PR's URL or <owner/repo>#<n>), got '$task'"
if [ "$type" = merged ]; then
  case "$#:${4:-}" in 4:yes|4:no) ;; *) die "merged takes yes or no" ;; esac
  add "$(now)" "$arm" "$task" merged - "$4"
  exit 0
fi
[[ "$type" =~ $TYPE_RE ]] || die "the type is ticket, plan, steer, review or fix (or merged), got '$type'"
[ $# -ge 4 ] || usage
positive "$4" || die "minutes must be a positive number, got '$4'"
note="$(shift 4; printf '%s' "$*" | tr '\t\r\n' '   ')"
add "$(now)" "$arm" "$task" "$type" "$4" "$note"
