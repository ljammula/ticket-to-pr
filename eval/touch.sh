#!/usr/bin/env bash
# Human minutes per merged PR (tracked, not a pass bar): one row per human touch on a ticket.
#
#   eval/touch.sh <arm> <task-or-PR> <type> <minutes> [note]   type: ticket|plan|steer|review|fix
#   eval/touch.sh <arm> <task-or-PR> merged yes|no              merged or not (the latest row counts)
#   eval/touch.sh --from-gh <owner/repo> <PR> [arm]             PR comments `t <type> <minutes> [note]`
#
# Rows go to $EVAL_TOUCHES, default $TP_HOME/touches.tsv ($TP_HOME default ~/.cache/ticket-to-pr):
# time, arm, task, type, minutes, note, tab-separated. --from-gh (arm default factory, task
# <owner/repo>#<PR>) adds each comment line `t <type> <minutes>` written by an owner, member or
# collaborator, in the PR's conversation or a review's summary, once (by comment id), and the PR's
# merged state from GitHub. eval/compare.py prints the minutes per arm.
set -euo pipefail
log="${EVAL_TOUCHES:-${TP_HOME:-$HOME/.cache/ticket-to-pr}/touches.tsv}"
usage() { sed -n '4,6s/^#   /usage: /p' "$0" >&2; exit 2; }
die() { echo "touch: $*" >&2; exit 2; }
MIN_RE='^([0-9]+\.?[0-9]*|\.[0-9]+)$'
TYPE_RE='^(ticket|plan|steer|review|fix)$'
# A comment line: t <type> <minutes> [note]
GH_RE='^[[:space:]]*t[[:space:]]+(ticket|plan|steer|review|fix)[[:space:]]+([0-9]+\.?[0-9]*|\.[0-9]+)([[:space:]]+(.*[^[:space:]]))?[[:space:]]*$'

word() { case "$1" in ''|*[[:space:]]*) return 1 ;; esac; }   # one word: no space, tab or newline
positive() { [[ "$1" =~ $MIN_RE ]] && awk -v m="$1" 'BEGIN { exit !(m > 0) }'; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
add() {   # add <time> <arm> <task> <type> <minutes> <note>
  mkdir -p "$(dirname "$log")"
  [ -s "$log" ] || printf 'time\tarm\ttask\ttype\tminutes\tnote\n' > "$log"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$log"
}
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
  task="$repo#$pr"
  # Each comment and review summary, one line of its body per row: key, time, login, line. Only
  # people with a role on the repo count (anyone can comment on a public PR).
  # shellcheck disable=SC2016  # jq's variables, not the shell's
  jqs='.[] | select((.author_association // "") | test("^(OWNER|MEMBER|COLLABORATOR)$"))
       | . as $c | (.body // "" | split("\n") | to_entries[])
       | ["\($k)\($c.id).\(.key)", ($c.created_at // $c.submitted_at // ""), ($c.user.login // "?"), (.value | sub("\r$"; ""))] | @tsv'
  comments="$(gh api --paginate "repos/$repo/issues/$pr/comments")" || die "gh api could not read $task's comments"
  reviews="$(gh api --paginate "repos/$repo/pulls/$pr/reviews")" || die "gh api could not read $task's reviews"
  merged="$(gh api "repos/$repo/pulls/$pr" | jq -r '.merged')" || die "gh api could not read $task"
  lines="$( { jq -r --arg k c "$jqs" <<<"$comments"; jq -r --arg k r "$jqs" <<<"$reviews"; } )" || die "unexpected gh api output for $task"
  added=0; seen=0
  while IFS=$'\t' read -r key at login line; do
    [[ "$line" =~ $GH_RE ]] || continue
    type="${BASH_REMATCH[1]}"; mins="${BASH_REMATCH[2]}"; note="${BASH_REMATCH[4]}"
    # The id is the comment's (and the line's): a rerun adds nothing twice.
    if [ -s "$log" ] && grep -qF "$(printf '\tgh:%s ' "$key")" "$log"; then seen=$((seen + 1)); continue; fi
    positive "$mins" || { echo "touch: skipped $key: $mins is not a positive number of minutes" >&2; continue; }
    add "${at:-$(now)}" "$arm" "$task" "$type" "$mins" "gh:$key @$login${note:+ $(printf '%s' "$note" | tr '\t' ' ')}"
    added=$((added + 1))
  done <<<"$lines"
  case "$merged" in true) m=yes ;; false) m=no ;; *) die "gh api gave no merged state for $task" ;; esac
  [ "$(merged_now "$arm" "$task")" = "$m" ] || add "$(now)" "$arm" "$task" merged - "$m"
  echo "touch: $task ($arm): $added touch(es) added, $seen already logged; merged $m; log $log"
  exit 0
fi

[ $# -ge 3 ] || usage
arm="$1"; task="$2"; type="$3"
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
