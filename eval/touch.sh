#!/usr/bin/env bash
# Human minutes per merged PR (tracked, not a pass bar): one row per human touch on a ticket.
#
#   eval/touch.sh <arm> <task-or-PR> <type> <minutes> [note]   type: ticket|plan|steer|review|fix
#   eval/touch.sh <arm> <task-or-PR> merged yes|no              merged or not (the latest row counts)
#   eval/touch.sh --from-gh <owner/repo> <PR> [arm] [--trust <login>]...   PR comments `t <type> <minutes> [note]`
#
# Rows go to $EVAL_TOUCHES, default $TP_HOME/touches.tsv ($TP_HOME default ~/.cache/ticket-to-pr):
# time, arm, task, type, minutes, note, source (cli, or gh for --from-gh's rows; a log from before has
# no source), tab-separated; control characters and bidi marks dropped. A PR's URL is logged as
# <owner/repo>#<n>. --from-gh (arm default factory, task <owner/repo>#<PR>) logs each comment line
# `t <type> <minutes>` written by an owner, member or collaborator, or a login given with --trust (never
# a bot), in the PR's conversation or a review's summary, outside code (fenced or indented 4+) and HTML
# comments and never from the runner's own comments; it counts the lines it skipped by role. A rerun
# makes that arm's gh rows for the PR match the comments as they are now (an edit replaces, a delete
# drops; rows you logged by hand stay). Once the PR is closed it adds its merged state.
# eval/compare.py prints the minutes per arm.
set -euo pipefail
# shellcheck source=local/lib/box.sh
. "$(cd "$(dirname "$0")/.." && pwd)/local/lib/box.sh"   # term_text
log="${EVAL_TOUCHES:-${TP_HOME:-$HOME/.cache/ticket-to-pr}/touches.tsv}"
usage() { sed -n '4,6s/^#   /usage: /p' "$0" >&2; exit 2; }
die() { echo "touch: $*" >&2; exit 2; }
MIN_RE='^([0-9]+\.?[0-9]*|\.[0-9]+)$'
TYPE_RE='^(ticket|plan|steer|review|fix)$'
# A comment line: t <type> <minutes> [note]; 4 spaces or a tab before it is an indented code block.
GH_RE='^ {0,3}t[[:space:]]+(ticket|plan|steer|review|fix)[[:space:]]+([0-9]+\.?[0-9]*|\.[0-9]+)([[:space:]]+(.*[^[:space:]]))?[[:space:]]*$'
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
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" | term_text; }   # no escape, C1 or bidi mark reaches the log
header() { [ -s "$log" ] || { mkdir -p "$(dirname "$log")"; printf 'time\tarm\ttask\ttype\tminutes\tnote\tsource\n' > "$log"; }; }
add() { header; row "$@" >> "$log"; }   # add <time> <arm> <task> <type> <minutes> <note> <source>
# awk's pid(task): pr_id for a task read from the log, which may predate pr_id (a URL, or mixed case).
# gh(): a row --from-gh wrote: source gh, or (a log from before the source column) six columns and
# the note of its comment key. A row logged by hand has source cli, whatever its note says.
# shellcheck disable=SC2016  # awk's fields, not the shell's
AWK_FNS='function pid(s,  a, u) {
  if (s ~ /^https?:\/\/(www\.)?github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/pull\/[1-9][0-9]*([\/?#].*)?$/) {
    u = s; sub(/^https?:\/\/(www\.)?github\.com\//, "", u); split(u, a, "/"); match(a[4], /^[0-9]+/)
    return tolower(a[1] "/" a[2]) "#" substr(a[4], 1, RLENGTH)
  }
  return s ~ /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+#[1-9][0-9]*$/ ? tolower(s) : s
}
function gh() { return $7 == "gh" || (NF == 6 && $6 ~ /^gh:[cr][0-9]+\.[0-9]+ @/) }'
merged_now() {   # the latest merged row's yes|no for <arm> <task>, or nothing
  [ -s "$log" ] || return 0
  awk -F'\t' -v a="$1" -v t="$2" "$AWK_FNS"'
    $2 == a && pid($3) == t && $4 == "merged" { split($6, w, " "); m = w[1] } END { print m }' "$log"
}

if [ "${1:-}" = --from-gh ]; then
  repo="${2:-}"; pr="${3:-}"
  [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "'$repo' is not <owner>/<repo>"
  [[ "$pr" =~ ^[1-9][0-9]*$ ]] || die "'$pr' is not a PR number"
  shift 3; arm=factory; got_arm=0; trusted=" "   # trusted: the --trust logins, lower case (GitHub ignores case)
  while [ $# -gt 0 ]; do
    case "$1" in
      --trust) [[ "${2:-}" =~ ^[A-Za-z0-9-]+$ ]] || die "--trust takes a GitHub login, got '${2:-}'"
               trusted="$trusted$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]') "; shift 2 ;;
      *) [ "$got_arm" = 0 ] || die "one arm, got '$arm' and '$1'"; arm="$1"; got_arm=1; shift ;;
    esac
  done
  word "$arm" || die "the arm is one word"
  command -v gh >/dev/null || die "gh is not installed"
  task="$(pr_id "$repo#$pr")"
  # Each comment and review summary, one line of its body per row: key, time, login, role (BOT for a
  # bot), line. Never the runner's own comments (the dev's gh posts them, with an agent's plan or a
  # PR's test log inside), nor a line in a code fence or an HTML comment (quoted output or hidden
  # text, not a touch). A fence closes only on its own kind and length, as GitHub renders it; a
  # comment at its first `-->`. Indented code is GH_RE's.
  # shellcheck disable=SC2016  # jq's variables, not the shell's
  jqs='.[] | select(.body // "" | sub("^\\s+"; "") | startswith($mark) | not)
       | . as $c | [(.body // "" | split("\n"))[] | sub("\r$"; "")] as $ls
       | (if (.user.type // "") == "Bot" then "BOT" else (.author_association // "NONE") end) as $role
       | foreach range(0; $ls | length) as $i ({open: null, com: false, out: false};
           $ls[$i] as $l | ($l | capture("^ {0,3}(?<f>```+|~~~+)(?<r>.*)$") // null) as $m
           | if .com then .out = false | .com = ($l | contains("-->") | not)
             elif .open == null then
               if $m != null and ($m.f[0:1] == "~" or ($m.r | contains("`") | not)) then .open = $m.f | .out = false
               else .out = true | .com = ($l | gsub("<!--.*?-->"; "") | contains("<!--")) end
             else .out = false
               | if $m != null and $m.f[0:1] == .open[0:1] and ($m.f | length) >= (.open | length) and ($m.r | test("^\\s*$"))
                 then .open = null else . end
             end;
           if .out then ["\($k)\($c.id).\($i)", ($c.created_at // $c.submitted_at // "-"), ($c.user.login // "?"), $role, $ls[$i]] else empty end)
       | @tsv'
  comments="$(gh api --paginate "repos/$repo/issues/$pr/comments")" || die "gh api could not read $task's comments"
  reviews="$(gh api --paginate "repos/$repo/pulls/$pr/reviews")" || die "gh api could not read $task's reviews"
  state="$(gh api "repos/$repo/pulls/$pr" | jq -r '"\(.merged):\(.state // "")"')" || die "gh api could not read $task"
  lines="$( { jq -r --arg k c --arg mark "$MARK" "$jqs" <<<"$comments"; jq -r --arg k r --arg mark "$MARK" "$jqs" <<<"$reviews"; } )" \
    || die "unexpected gh api output for $task"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  : > "$tmp/want"; : > "$tmp/skip"
  while IFS=$'\t' read -r key at login role line; do
    [[ "$line" =~ $GH_RE ]] || continue
    type="${BASH_REMATCH[1]}"; mins="${BASH_REMATCH[2]}"; note="${BASH_REMATCH[4]}"
    # Anyone can comment on a public PR: only a role on the repo or --trust counts, never a bot.
    case "$role:$trusted" in
      OWNER:*|MEMBER:*|COLLABORATOR:*) ;;
      BOT:*) printf '%s\t%s\n' "$role" "$login" >> "$tmp/skip"; continue ;;
      *" $(printf '%s' "$login" | tr '[:upper:]' '[:lower:]') "*) ;;
      *) printf '%s\t%s\n' "$role" "$login" >> "$tmp/skip"; continue ;;
    esac
    positive "$mins" || { echo "touch: skipped $key: $mins is not a positive number of minutes" >&2; continue; }
    row "$at" "$arm" "$task" "$type" "$mins" "gh:$key @$login${note:+ $(printf '%s' "$note" | tr '\t' ' ')}" gh >> "$tmp/want"
  done <<<"$lines"
  # A member of a private org can read as CONTRIBUTOR with some tokens: say what was skipped, by role.
  if [ -s "$tmp/skip" ]; then
    by="$(awk -F'\t' '{ n[$1]++; if (!(($1, $2) in s)) { s[$1, $2] = 1; w[$1] = w[$1] " @" $2 } }
      END { for (r in n) print r " " n[r] " (" substr(w[r], 2) ")" }' "$tmp/skip" | LC_ALL=C sort | paste -s -d';' - | sed 's/;/; /g' | term_text)"
    echo "touch: skipped $(wc -l < "$tmp/skip" | tr -d ' ') touch line(s) from authors with no role on $repo, by role: $by; --trust <login> counts a person's" >&2
  fi
  # This arm's gh rows for this PR become the comments' rows now (key: arm, PR, comment id and line):
  # a rerun adds nothing twice, an edited comment's rows are replaced, a deleted one's go. Rows read
  # as the comments' rows are written (PR id normalised, source gh), so an old log compares equal.
  : > "$tmp/have"
  [ ! -s "$log" ] || awk -F'\t' -v OFS='\t' -v a="$arm" -v t="$task" "$AWK_FNS"'
    NR > 1 && $2 == a && pid($3) == t && $4 != "merged" && gh() { print $1, $2, t, $4, $5, $6, "gh" }' "$log" > "$tmp/have"
  LC_ALL=C sort -o "$tmp/want" "$tmp/want"; LC_ALL=C sort -o "$tmp/have" "$tmp/have"
  new="$(LC_ALL=C comm -13 "$tmp/have" "$tmp/want" | wc -l | tr -d ' ')"
  gone="$(LC_ALL=C comm -23 "$tmp/have" "$tmp/want" | wc -l | tr -d ' ')"
  if [ "$new" != 0 ] || [ "$gone" != 0 ]; then
    header; next="$(mktemp "$log.XXXXXX")"
    awk -F'\t' -v a="$arm" -v t="$task" "$AWK_FNS"'!(NR > 1 && $2 == a && pid($3) == t && $4 != "merged" && gh())' "$log" > "$next"
    cat "$tmp/want" >> "$next"; mv "$next" "$log"
  fi
  # A merged row only once the PR is closed: an open PR is not settled.
  case "$state" in true:*) m=yes ;; false:closed) m=no ;; false:open) m="" ;; *) die "gh api gave no merged state for $task" ;; esac
  [ -z "$m" ] || [ "$(merged_now "$arm" "$task")" = "$m" ] || add "$(now)" "$arm" "$task" merged - "$m" gh
  echo "touch: $task ($arm): $(wc -l < "$tmp/want" | tr -d ' ') touch(es) from comments, $new new, $gone dropped (edited or deleted); $([ -n "$m" ] && echo "merged $m" || echo "open: no merged row yet"); log $log"
  exit 0
fi

[ $# -ge 3 ] || usage
arm="$1"; task="$(pr_id "$2")"; type="$3"
word "$arm" || die "the arm is one word (factory, bare, interactive...), got '$arm'"
word "$task" || die "the task or PR is one word (an id, a PR's URL or <owner/repo>#<n>), got '$task'"
if [ "$type" = merged ]; then
  case "$#:${4:-}" in 4:yes|4:no) ;; *) die "merged takes yes or no" ;; esac
  add "$(now)" "$arm" "$task" merged - "$4" cli
  exit 0
fi
[[ "$type" =~ $TYPE_RE ]] || die "the type is ticket, plan, steer, review or fix (or merged), got '$type'"
[ $# -ge 4 ] || usage
positive "$4" || die "minutes must be a positive number, got '$4'"
note="$(shift 4; printf '%s' "$*" | tr '\t\r\n' '   ')"
add "$(now)" "$arm" "$task" "$type" "$4" "$note" cli
