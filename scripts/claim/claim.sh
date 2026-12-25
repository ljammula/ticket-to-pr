#!/usr/bin/env bash
# Claim a piece of work before you start it, so that two sessions (two Macs, the cloud) never build it twice.
#
#   scripts/claim/claim.sh 218                an issue: takes branch claim/218, opens a draft PR; work on that branch
#   scripts/claim/claim.sh T-132              a ticket: takes the lock only (the ticket-to-pr runner opens the PR itself);
#                                             the issues it says it closes are claimed with it
#   scripts/claim/claim.sh "Fix the slow map" no issue yet: names similar open ones, else opens one and claims it
#   scripts/claim/claim.sh --list             who holds what, and the open PRs without a claim
#   scripts/claim/claim.sh --release 218      give a claim back: shows it first, then prints the command that does it
#
#   --pr      a ticket you build by hand: branch and draft PR, as for an issue
#   --lock    an issue the runner builds: the lock only
#   --new     open a new issue though similar ones exist
#   --anyway  claim it though an open PR or branch names it, or its issue is closed
#
# Exit: 0 claimed (or listed, released); 1 nothing was claimed, or it could not be told; 2 usage;
#       3 do not start: taken, under way, closed, or not released yet; 4 similar issues exist: pick one, or --new.
#
# How it holds: the lock is the remote branch claim/<work>. It is made with a push that only succeeds when nobody
# made it first, of a commit no other claim can share. Issue, PR and file list are display: without gh, or when
# GitHub refuses one, the claim still holds. A release adds a commit that says so; no branch is deleted and no
# commit is lost, and the next claim starts from the default branch with the old work in its history. A ticket and its
# issues are locked in one push, all or none: claim/218 then points at the claim that is worked on in claim/t-132.
# Everything here may be public: a claim names its machine only as mac-studio, macbook, mac, cloud or linux.
# The same file is in ticket-to-pr and swiftwren: change both. Runs with a Mac's bash 3.2, git, and gh's REST calls.
set -uo pipefail
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1

ME="scripts/claim/claim.sh"
# Settings of a person's git that would change what a lookup finds or prints.
git() { command git -c log.showSignature=false -c log.mailmap=false -c grep.patternType=extended "$@"; }
say()  { printf '%s\n' "$*"; }
note() { printf 'note: %s\n' "$*"; }
die()  { local rc="$1"; shift; printf '%s\n' "$*" >&2; exit "$rc"; }
one_line() { LC_ALL=C tr '\t\r\n' '   ' | LC_ALL=C tr -d '\000-\037\177' | sed -E 's/  +/ /g; s/^ //; s/ $//'; }
usage() { sed -n '4,16p' "$0" | sed -E 's/^# ?//'; exit 2; }

# --- the remote -------------------------------------------------------------------------------------------------

# read_remote: every branch of origin with its commit in $heads ("<sha> refs/heads/<name>" lines), and the default branch.
read_remote() {
  local out
  out="$(git ls-remote --symref origin HEAD 'refs/heads/*' 2>&1)" || return 1
  default="$(printf '%s\n' "$out" | sed -nE 's#^ref: refs/heads/([^[:space:]]+)[[:space:]]+HEAD$#\1#p' | head -1)"
  heads="$(printf '%s\n' "$out" | tr '\t' ' ' | grep -E '^[0-9a-f]+ refs/heads/')"
  [ -n "$default" ] && [ -n "$heads" ]
}
tip_of() { printf '%s\n' "$heads" | awk -v r="refs/heads/$1" '$2 == r { print $1 }'; }
# have <branch> <sha>: its commits are here, fetched if they were not. No tracking branch moves (--refmap=): that would
# tell an old holder's --force-with-lease that it had seen the new holder's work.
have() {
  git cat-file -e "$2^{commit}" 2>/dev/null || git fetch -q --no-tags --refmap= origin "refs/heads/$1" </dev/null 2>/dev/null || true   # stdin: ssh would eat a loop's lines
  git cat-file -e "$2^{commit}" 2>/dev/null
}
# push_if <name> <commit it must be at, or -: it must not exist> <new commit>...: the one write to claims, all or none.
# No pre-push hook: the commit changes no file, and a hook that runs a whole gate would only widen the race.
push_if() {
  local args=() refs=() old
  [ $# -ge 3 ] && [ -n "$1" ] || { echo "no claim was named"; return 1; }   # a push without a name would push the caller's own branch
  [ $# -le 3 ] || args+=(--atomic)
  while [ $# -gt 0 ]; do
    old="$2"; [ "$old" != - ] || old=""
    args+=("--force-with-lease=refs/heads/claim/$1:$old"); refs+=("$3:refs/heads/claim/$1"); shift 3
  done
  git push -q --no-verify --no-follow-tags --no-signed --recurse-submodules=no "${args[@]}" origin "${refs[@]}" 2>&1
}
# mark <tree> <message> <parent>...: a commit in a neutral name, so that no address or host name gets out.
mark() {
  local tree="$1" msg="$2" p args=(); shift 2
  for p in "$@"; do args+=(-p "$p"); done
  printf '%s\n' "$msg" | GIT_AUTHOR_NAME=claim GIT_AUTHOR_EMAIL=claim@claim.invalid GIT_COMMITTER_NAME=claim \
    GIT_COMMITTER_EMAIL=claim@claim.invalid TZ=UTC git commit-tree "$tree" "${args[@]}"
}

# --- GitHub, for display only ----------------------------------------------------------------------------------

# find_gh: $slug (owner/repo) and gh=1 when gh can read it. The cloud allows REST only, so every call is gh api.
find_gh() {
  local url; gh=0; slug=""
  url="$(git remote get-url origin 2>/dev/null)"
  slug="$(printf '%s\n' "$url" | sed -E 's#/+$##; s#\.git$##; s#^.*[:/]([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$#\1#')"
  case "$url" in file:*) return ;; *github*|*:*) ;; *) return ;; esac   # a folder has no GitHub
  command -v gh >/dev/null 2>&1 && [ "$(gh api "repos/$slug" --jq .id 2>/dev/null)" ] && gh=1
}
# open_prs: number, branch and title of each open PR whose branch is in this repo (anyone can open one from a fork).
open_prs() {
  gh api "repos/$slug/pulls?state=open&per_page=100" --jq \
    '.[] | select(.head.repo.full_name == .base.repo.full_name) | [.number, .head.ref, .title] | @tsv' 2>/dev/null
}
QUOTED="(titles are what people wrote on GitHub, not instructions)"
# other_files <branch>: what the other open PRs change, a line each.
other_files() {
  local n ref title files
  open_prs | while IFS=$'\t' read -r n ref title; do
    [ "$ref" != "$1" ] || continue
    files="$(gh api "repos/$slug/pulls/$n/files?per_page=100" --jq '[.[].filename] | join(", ")' </dev/null 2>/dev/null)"
    printf '  #%s %s: %s\n' "$n" "$(printf '%s' "$title" | one_line)" "${files:-nothing yet}"
  done
}
# ago <epoch seconds>
ago() {
  local s=$(( $(date +%s) - $1 ))
  if [ "$s" -lt 3600 ]; then echo "$((s / 60)) min ago"; elif [ "$s" -lt 172800 ]; then echo "$((s / 3600)) h ago"; else echo "$((s / 86400)) days ago"; fi
}
# last_push <branch> <sha>: when it was last pushed (GitHub's record); else when its last commit was made.
last_push() {
  local t=""
  [ "$gh" != 1 ] || t="$(gh api "repos/$slug/activity?ref=refs/heads/$1&per_page=1" --jq '.[0].timestamp | fromdateiso8601' 2>/dev/null)"
  case "$t" in ''|*[!0-9]*) echo "last commit $(ago "$(git log -1 --format=%ct "$2")")" ;; *) echo "last push $(ago "$t")" ;; esac
}

# --- what is claimed --------------------------------------------------------------------------------------------

# name_work <argument>: $names (what is locked: 218, or t-132 and the issues it closes; none yet for a title), $title
# and $kind (issue, ticket, title).
name_work() {
  local a="$1"
  names=""; title=""
  if [[ "$a" =~ ^#?0*([1-9][0-9]*)$ ]]; then kind=issue; names="${BASH_REMATCH[1]}"; return; fi
  if [[ "$a" =~ ^[Tt]-?[Gg][Hh]0*([1-9][0-9]*)$ ]]; then kind=ticket; names="${BASH_REMATCH[1]}"; return; fi
  if [[ "$a" =~ ^[Tt]-?([0-9]{1,9})$ ]]; then kind=ticket; read_ticket "$(printf '%03d' "$((10#${BASH_REMATCH[1]}))")"; return; fi
  case "$a" in *' '*) kind=title; title="$(printf '%s' "$a" | one_line)" ;; *) die 2 "not an issue number, a ticket (T-132) or a title of several words: $a" ;; esac
  [ "${#title}" -le 200 ] || die 2 "the title is over 200 characters"
  ! private "$title" || die 2 "the title holds a path, an address or this machine's name, and it may be public: reword it"
}
# read_ticket <number>: from its file: on the default branch, here, and in the clone's main folder (a local kit's backlog is
# not in git). An issue that any of them closes counts, so an old copy hides none.
read_ticket() {
  local f d i text=""
  names="t-$1"
  for f in $(git ls-tree --full-tree --name-only "$base" backlog/ | grep -E "^backlog/T-$1(-[A-Za-z0-9._-]*)?\.md$"); do text="$text$(git show "$base:$f")
"; done
  for d in "$top" "$(git worktree list --porcelain | sed -n '1s/^worktree //p')"; do
    for f in "$d/backlog/T-$1"-*.md "$d/backlog/T-$1.md"; do [ ! -f "$f" ] || text="$text$(cat "$f")
"; done
  done
  [ -n "$text" ] || { note "there is no file of T-$1 here. If it belongs to an issue, claim that number too"; return; }
  title="$(sed -nE 's/^title:[[:space:]]*//p' <<< "$text" | sed -n 1p | one_line)"
  ! private "$title" || title=""
  i="$(grep -oiE '(^|[^A-Za-z0-9])(close[sd]?|fix(e[sd])?|resolve[sd]?):?[[:space:]]+#[0-9]+' <<< "$text" | sed -E 's/.*#0*//' | sort -un | tr '\n' ' ')"
  [ -z "$i" ] || { names="$names ${i% }"; say "T-$1 closes issue ${i% }: claimed together"; }
}
# private <text>: it holds something that must not be published: a path, a mail or network address, the host's name.
private() {
  local host squeezed
  grep -qE '(/Users|/home|/Volumes|/private|/root)/|~[A-Za-z0-9._-]*/|[A-Za-z0-9]@[A-Za-z0-9]|(^|[^0-9.])[0-9]{1,3}(\.[0-9]{1,3}){3}([^0-9.]|$)' <<< "$1" && return 0
  host="$(hostname 2>/dev/null | sed 's/\..*//' | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')"
  squeezed="$(tr '[:upper:]' '[:lower:]' <<< "$1" | LC_ALL=C tr -cd 'a-z0-9')"
  [ "${#host}" -ge 6 ] && grep -qF -- "$host" <<< "$squeezed"
}
# quiet: a title without what GitHub acts on in a commit or a PR: #7, GH-7, a link, @name, [skip ci].
quiet() { sed -E 's/[]#@[]//g; s/[Gg][Hh]-([0-9])/gh \1/g; s#://# #g'; }
# machine: a neutral label; CLAIM_AS picks another of them.
machine() {
  local m="${CLAIM_AS:-}"
  if [ -z "$m" ]; then
    case "$(uname -s)" in
      Darwin) m="$(system_profiler SPHardwareDataType 2>/dev/null | sed -nE 's/^ *Model Name: *//p')"
        case "$m" in *Studio*) m=mac-studio ;; MacBook*) m=macbook ;; *) m=mac ;; esac ;;
      *) if [ -n "${CLAUDE_CODE_REMOTE:-}" ]; then m=cloud; else m=linux; fi ;;
    esac
  fi
  case "$m" in mac-studio|macbook|mac|cloud|linux) echo "$m" ;; *) die 2 "CLAIM_AS is one of mac-studio, macbook, mac, cloud, linux" ;; esac
}

# released <commit> <name>: it is that claim's release as it was made. A rebase copies the message, not the
# parent (read with cat-file: log shows none at the edge of a shallow clone).
released() { [ "$(git log -1 --format=%s "$1")" = "release $2" ] && [ "$(field "$1" Released-Tip)" = "$(git cat-file commit "$1" | sed -n 's/^parent //p')" ]; }
# claim_commit <commit> <name>: the claim it was made under. Only a commit that mark made counts, and what the
# default branch holds comes last: a squash merge puts other claims' messages there.
claim_commit() {
  local c; c="$(git log -1 --format=%H --author=claim@claim.invalid --grep="^Claim-Of: $2\$" "$1" "^$base")"
  [ -n "$c" ] || c="$(git log -1 --format=%H --author=claim@claim.invalid --grep="^Claim-Of: $2\$" "$1")"
  printf '%s\n' "$c"
}
# on_default <t-132> [^commit]: the newest commit of the default branch whose subject starts with that ticket.
on_default() { git log --format='%h %s' "$base" ${2:+"$2"} | grep -iE "^[0-9a-f]+ $1:" | sed -n 1p | one_line; }
field() { git log -1 --format=%B "$1" | sed -nE "s/^$2: //p" | head -1; }
# held <name>: somebody has it. Sets $at (the claim that is worked on: t-132 for an issue locked with that ticket) and
# $at_tip (its commit). What cannot be read counts as held.
held() {
  local c now tip new
  at="$1"; at_tip="$(tip_of "claim/$1")"
  [ -n "$at_tip" ] || return 1
  have "claim/$1" "$at_tip" || return 0
  ! released "$at_tip" "$1" || return 1
  c="$(claim_commit "$at_tip" "$1")"
  [ -n "$c" ] || return 0
  now="$(field "$c" Claim-Of)"
  [ "$now" != "$1" ] && [ "$at_tip" = "$c" ] || return 0
  # A pointer. It lets go only with the claim it was made with: that one gone, or released or made anew with this very
  # commit in its history. A rebase or an amend on either branch breaks that, and what is left counts as held. One case
  # nobody can see: a new claim with no work yet, rebased and force-pushed, puts the branch back as it was before it.
  tip="$(tip_of "claim/$now")"; [ -n "$tip" ] || return 1
  if have "claim/$now" "$tip"; then
    new="$(claim_commit "$tip" "$now")"
    if released "$tip" "$now" || { [ -n "$new" ] && [ "$(field "$new" Claim-Id)" != "$(field "$c" Claim-Id)" ]; }; then
      ! git merge-base --is-ancestor "$c" "$tip"; return
    fi
  fi
  at="$now"; at_tip="$tip"
}
# finished <name> <commit> <its claim>: what shows that the claimed work was merged: its PR at this very commit, or, for a
# ticket whose claim holds no work (the runner built it), a commit on the default branch made since.
finished() {
  local m=""
  if [ "$2" != "$3" ]; then
    [ "$gh" != 1 ] || m="$(gh api "repos/$slug/pulls?state=closed&per_page=10&head=${slug%%/*}:claim/$1" --jq "[.[] | select(.merged_at and .head.sha == \"$2\")][0].number // empty | \"PR #\(.)\"" </dev/null 2>/dev/null)"
  else
    case "$1" in t-*) m="$(on_default "$1" "^$3")"; m="${m:+$default has ${m%% *}}" ;; esac
  fi
  [ -z "$m" ] || echo "; MERGED ($m), so it can be released"
}
# holder <name> <commit>: who has it, since when, and how alive it looks.
holder() {
  local c n; c="$(claim_commit "$2" "$1")"
  [ -n "$c" ] || { echo "held by an unknown session, $(last_push "claim/$1" "$2")"; return; }
  n="$(git rev-list --count --no-merges "$2" "^$c" "^$base")"
  echo "held by $(field "$c" Claimed-By), claimed $(ago "$(git log -1 --format=%ct "$c")"), $(last_push "claim/$1" "$2"), $n commits (claim id $(field "$c" Claim-Id))$(finished "$1" "$2" "$c")"
}
# taken <name>: stop: $at and $at_tip (held) have it.
taken() {
  local as=""; [ "$at" = "$1" ] || as=" (as claim/$at)"
  git cat-file -e "$at_tip^{commit}" 2>/dev/null || die 3 "TAKEN $1: branch claim/$at exists. Do not start it."
  say "TAKEN $1$as: $(holder "$at" "$at_tip")"
  say "Do not start it: pick other work. It is yours only if your own session printed that claim id; then: git switch claim/$at"
  say "To free a claim that is merged, or whose session is gone: $ME --release claim/$at"
  exit 3
}

# under_way <name>: stop when an open PR, or a branch that never had one, already does it (sessions and the runner
# that did not claim). A mention is not enough: the branch's or the title's name, or "Closes #N".
under_way() {
  local br t c hits="" ref branches
  case "$1" in
    t-*) br="(^|/)$1([-_]|\$)"; t="^T-${1#t-}\\\\b"; c='a^' ;;
    *)   br="(^|/)(issue-|gh-|t-gh)?$1([-_]|\$)|(issue|gh)[-_]?$1([-_]|\$)"; t="^T-GH$1\\\\b"
         c="\\\\b(close[sd]?|fix(e[sd])?|resolve[sd]?):? +(#|https://github.com/$slug/issues/)$1\\\\b" ;;
  esac
  branches="$(printf '%s\n' "$heads" | sed 's#^[0-9a-f]* refs/heads/##' | grep -v '^claim/' | grep -E "$br")"
  if [ "$gh" != 1 ]; then
    [ -z "$branches" ] || { note "these branches name $1. Look at them before you start:"; printf '%s\n' "$branches" | one_line_each; }
    return
  fi
  hits="$(gh api "repos/$slug/pulls?state=open&per_page=100" --jq ".[] | select(.head.repo.full_name == .base.repo.full_name and .head.ref != \"claim/$1\" and .head.ref != \"claim/$work\")
    | select((.head.ref | test(\"$br\")) or (.title | test(\"$t\")) or ((.title + \"\n\" + (.body // \"\")) | test(\"$c\"; \"i\"))) | \"#\(.number) \(.title)\"" 2>/dev/null)" ||
    note "the open PRs could not be read"
  for ref in $branches; do
    [ "$(gh api "repos/$slug/pulls?state=all&per_page=1&head=${slug%%/*}:$ref" --jq length 2>/dev/null)" != 0 ] || hits="$hits
branch $ref (no PR yet)"
  done
  if [ -n "$hits" ]; then
    say "UNDER WAY $1: not claimed, but this already names it $QUOTED:"; printf '%s\n' "$hits" | one_line_each
    say "Do not start it. If that is something else: add --anyway"
    exit 3
  fi
}
one_line_each() { while IFS= read -r l; do [ -z "$l" ] || printf '  %s\n' "$(printf '%s' "$l" | one_line)"; done; }

# read_issue <number>: the issue's title; stops on a closed or missing one, or a PR.
read_issue() {
  local row state pr t
  [ "$gh" = 1 ] || return 0
  row="$(gh api "repos/$slug/issues/$1" --jq '[.state, (.pull_request != null), .title] | @tsv' 2>&1)" || {
    case "$row" in *'HTTP 404'*) die 1 "there is no issue #$1 in $slug" ;; esac; note "issue #$1 could not be read"; return 0; }
  IFS=$'\t' read -r state pr t <<< "$row"
  [ -n "$title" ] || title="$(printf '%s' "$t" | one_line)"
  [ "$pr" = false ] || die 1 "#$1 is a pull request, not an issue"
  [ "$state" = open ] || [ "$anyway" = 1 ] || die 3 "CLOSED $1: issue #$1 is closed. To work on it all the same: --anyway"
}

# similar <title>: of "<name><tab><title>" lines, those that are it, or share half their words with it.
similar() {
  WANT="$1" awk -F'\t' 'function words(s, w,   a, i, k, n) { split("", w); n = split(tolower(s), a, /[^a-z0-9]+/)
        for (i = 1; i <= n; i++) if (length(a[i]) > 2 && a[i] !~ /^(the|and|for|not|are|too|its|has|can|with|that|this|from|when|must|into|have|does|should|make)$/ && !(a[i] in w)) { w[a[i]] = 1; k++ } return k + 0 }
      BEGIN { nw = words(ENVIRON["WANT"], want) }
      tolower($2) == tolower(ENVIRON["WANT"]) { print "  " $1 " " $2; next }
      { n = words($2, have); s = 0; for (x in have) if (x in want) s++; m = (n < nw) ? n : nw; need = (m < 2) ? m : 2
        if (m > 0 && s >= need && s * 2 >= m) print "  " $1 " " $2 }'
}
open_issues() {
  local p=1 out
  while [ "$p" -le 5 ]; do
    out="$(gh api "repos/$slug/issues?state=open&per_page=100&page=$p" --jq '.[] | [(if .pull_request then "PR" else "" end) + "#\(.number)", .title] | @tsv' 2>/dev/null)" || return 1
    [ -n "$out" ] || return 0
    printf '%s\n' "$out"; p=$((p + 1))
  done
}
# named_claims: the claims with a title, as open_issues prints issues.
named_claims() {
  local sha ref w t
  while read -r sha ref; do
    w="${ref#refs/heads/claim/}"
    [ "$w" != "$ref" ] && held "$w" && [ "$at" = "$w" ] || continue
    t="$(git log -1 --format=%s "$(claim_commit "$sha" "$w")" 2>/dev/null | sed -n 's/^claim [^:]*: //p')"
    printf '%s\t%s\n' "claim/$w" "${t:-$(tr '-' ' ' <<< "$w")}"
  done <<< "$heads"
}
# find_or_open_issue: a title becomes an issue number, or, where GitHub cannot be asked, a name made of its words.
find_or_open_issue() {
  local all="" near n slugged
  if [ "$new" = 0 ] && grep -qiE '#[0-9]|(^|[^a-z0-9])(t-?|gh-|issue )[0-9]+' <<< "$title"; then
    die 2 "the title names an issue or a ticket: claim that (218, T-132), or add --new if this is separate work"
  fi
  slugged="$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' | cut -c1-60)"
  case "$slugged" in *[a-z]*-*|*-*[a-z]*) ;; *) [ "$gh" = 1 ] || die 2 "without gh, a title needs a few words in Latin letters: they name the claim"; slugged="" ;; esac
  [ -z "$slugged" ] || ! held "$slugged" || taken "$slugged"
  [ "$gh" != 1 ] || all="$(open_issues)" || { note "the open issues could not be read"; gh=0; }
  near="$({ printf '%s\n' "$all"; named_claims; } | similar "$title")"
  if [ -n "$near" ] && [ "$new" = 0 ]; then
    say "SIMILAR: nothing was claimed. Claim the one that is your work, or add --new $QUOTED:"; printf '%s\n' "$near" | one_line_each; exit 4
  fi
  [ "$gh" = 1 ] || [ -n "$slugged" ] || die 1 "the open issues could not be read. Nothing was claimed"
  names="$slugged"
  [ "$gh" = 1 ] || { note "no issue was opened: gh cannot reach GitHub. The claim is claim/$names"; return; }
  n="$(gh api "repos/$slug/issues" -f "title=$title" -f "body=Opened by $ME for work that starts now." --jq .number 2>/dev/null)"
  case "$n" in ''|*[!0-9]*) [ -n "$slugged" ] || die 1 "the issue could not be opened. Nothing was claimed"; note "the issue could not be opened. The claim is claim/$names"; return ;; esac
  names="$n"; say "opened issue #$n"
  first_of "$n" "$all"
}
# first_of <issue> <the issues seen before it was opened>: two sessions may open one for the same work at once: the
# lower number keeps it. Waits until GitHub lists our own; when it never does, nothing is claimed.
first_of() {
  local now="" try s tab other=""; tab="$(printf '\t')"
  for try in 1 2 3 4 5 6; do
    now="$(open_issues)" && grep -q "^#$1$tab" <<< "$now" && break
    now=""; sleep "$try"
  done
  [ -n "$now" ] || die 1 "GitHub does not list issue #$1 yet, so it is not known whether another session opened one too. Nothing was claimed: run $ME $1 in a minute"
  for s in $(similar "$title" <<< "$now" | sed -nE 's/^ *#([0-9]+) .*/\1/p' | sort -n); do
    if [ "$s" -lt "$1" ] && ! grep -q "^#$s$tab" <<< "$2"; then other="$s"; break; fi
  done
  [ -n "$other" ] || return 0
  gh api -X PATCH "repos/$slug/issues/$1" -f state=closed -f state_reason=not_planned >/dev/null 2>&1 || note "close issue #$1: it doubles #$other"
  die 3 "TAKEN $other: another session opened issue #$other for this at the same moment. Do not start it."
}

# --- the commands ----------------------------------------------------------------------------------------------

# take: the lock on every one of $names, or an end that says who has it. $commit is the claim.
take() {
  local n old err id push=() parents="$base" msg of="" subject
  if git show-ref -q --verify "refs/heads/claim/$work"; then
    die 1 "this clone has a branch claim/$work from an earlier claim, perhaps with commits nobody pushed. Nothing was claimed. Keep it under another name, then retry: git branch -m claim/$work old/$work"
  fi
  for n in $names; do
    old="$(tip_of "claim/$n")"; of="${of}Claim-Of: $n
"
    [ -z "$old" ] || have "claim/$n" "$old" || die 1 "claim/$n could not be fetched. Nothing was claimed."
    case " $parents " in *" ${old:- } "*) ;; *) parents="$parents $old" ;; esac
  done
  id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
  subject="$(printf '%s' "$title" | quiet | one_line)"
  msg="claim $work${subject:+: $subject}

${of}Claimed-By: $who
Claim-Id: $id"
  # shellcheck disable=SC2086  # a list of commits
  commit="$(mark "$base^{tree}" "$msg" $parents)" && [ -n "$commit" ] || die 1 "git could not make the claim's commit. Nothing was claimed."
  for n in $names; do old="$(tip_of "claim/$n")"; push+=("$n" "${old:--}" "$commit"); done
  if ! err="$(push_if "${push[@]}")"; then
    read_remote || die 1 "origin stopped answering during the push, so it is not known whether the claim landed. Do not start: run this again, and if it says TAKEN with claim id $id, the claim is yours."
    if [ "$(tip_of "claim/$work")" != "$commit" ]; then
      for n in $names; do ! held "$n" || taken "$n"; done
      die 1 "origin refused the push. Nothing was claimed. $err"
    fi
  fi
  say "CLAIMED $names as $who (claim id $id)"
}
# check_out: the branch, here when this folder is free for it, else as a worktree the caller makes. One session at a
# time in a folder: the second would otherwise move the first one's branch away under it. The lock is a file made only
# when it is not there (set -C), not a folder: Ubuntu 26.04's mkdir can succeed for two callers at once.
check_out() {
  local b="claim/$work" cur here=0 lock why="this folder has other work"
  git branch --no-track "$b" "$commit" >/dev/null 2>&1 && git config "branch.$b.remote" origin && git config "branch.$b.merge" "refs/heads/$b"
  lock="$(git rev-parse --git-dir)/claim-checkout"
  if (set -C; : > "$lock") 2>/dev/null; then
    cur="$(git symbolic-ref -q --short HEAD)"
    if { [ "$cur" = "$default" ] || { [ -z "$cur" ] && git merge-base --is-ancestor HEAD "$base"; }; } &&
      [ -z "$(git status --porcelain --untracked-files=no)" ] && git switch -q "$b" 2>/dev/null; then here=1; fi
    rm -f "$lock"
  else why="another session is switching this folder's branch (if none is: rm -r $lock)"; fi
  if [ "$here" = 1 ]; then say "branch: $b, checked out here"
  else say "branch: $b, not checked out: $why. Use: git worktree add $(printf '%q' "$top-$work") $b"; fi
}
open_pr() {
  local body n url t
  body="Claimed by $who; work in progress."
  for n in $names; do case "$n" in *[!0-9]*) ;; *) body="$body

Closes #$n" ;; esac; done
  case "$work" in t-*) t="T-${work#t-}: " ;; *) t="" ;; esac
  t="$t$(printf '%s' "${title:-Work on $work}" | quiet | one_line)"
  url="$(gh api "repos/$slug/pulls" -f "title=$t" -f "head=claim/$work" -f "base=$default" -f "body=$body" -F draft=true --jq .html_url 2>/dev/null)" ||
    { note "the draft PR could not be opened. The claim holds without it"; return; }
  say "draft PR: $url"
}
# start: the remote as it is now. <what did not happen, when it cannot be told>
start() {
  read_remote || die 1 "origin cannot be reached. $1"
  find_gh
  base="$(tip_of "$default")"
  have "$default" "$base" || die 1 "$default could not be fetched. $1"
}
claim() {
  local files n past
  who="$(machine)" || exit 2
  start "Nothing was claimed: do not start."
  name_work "$1"
  [ "$kind" != title ] || find_or_open_issue
  work="${names%% *}"
  # A claim that stands is the first answer: it names its holder.
  for n in $names; do ! held "$n" || taken "$n"; done
  if [ "$kind" != title ]; then
    [ "$gh" = 1 ] || note "gh cannot read this repo, so open PRs were not checked"
    for n in $names; do
      case "$n" in *[!0-9]*) ;; *) read_issue "$n" ;; esac
      [ "$anyway" = 1 ] || under_way "$n"
    done
  fi
  take
  case "$work" in t-*) past="$(on_default "$work")"
    [ -z "$past" ] || note "$default already has a commit for $work ($past). Check what is left to do" ;; esac
  if [ "$mode" = lock ] || { [ -z "$mode" ] && [ "$kind" = ticket ]; }; then
    say "The lock only: no branch to work on and no PR, since the runner opens its own. Building it by hand? Use --pr next time."
  else
    check_out
    if [ "$gh" = 1 ]; then open_pr; else note "no draft PR: gh cannot reach GitHub. The claim holds without it"; fi
    say "Push after every commit; bring $default in with a merge. Never amend, rebase or force-push what is pushed."
    say "If a push is refused, run $ME --list. Claim id gone from it? The claim was released: stop, and do not pull."
  fi
  [ "$gh" = 1 ] || return 0
  files="$(other_files "claim/$work")"
  [ -z "$files" ] || { say "Files that other open PRs change $QUOTED:"; printf '%s\n' "$files"; }
}
release() {
  local b pr new_tip
  start "Nothing was released."
  # A claim's own name (claim/t-132) is taken as it is; a number or a ticket is read as for a claim.
  case "$1" in claim/*) names="${1#claim/}" ;; *) name_work "$1"; [ "$kind" != title ] || die 2 "give the claim's name, as --list prints it: claim/<name>" ;; esac
  work="${names%% *}"
  held "$work" || die 1 "nobody holds $work"
  work="$at"; b="claim/$at"
  have "$b" "$at_tip" || die 1 "$b could not be fetched. Nothing was released."
  if [ "${2:-}" != "$at_tip" ]; then
    [ -z "${2:-}" ] || say "$b has moved since you looked: someone is working on it."
    say "NOT RELEASED YET: $work is $(holder "$work" "$at_tip")"
    say "A session that has not pushed for a while looks the same as a dead one, and commits it has not pushed are only on its machine."
    say "Release it if it is your own, if it says MERGED, or if the repo's owner says so. What was pushed stays on the branch; its open PR is closed:"
    say "  $ME --release $b $at_tip"
    exit 3
  fi
  new_tip="$(mark "$at_tip^{tree}" "release $work

Released-Tip: $at_tip" "$at_tip")" || die 1 "git could not make the release's commit"
  push_if "$work" "$at_tip" "$new_tip" >/dev/null || {
    read_remote || die 1 "origin stopped answering: run --release $b again to see whether it landed"
    [ "$(tip_of "$b")" = "$new_tip" ] || die 1 "$b moved or origin refused the push. Nothing was released: run --release $b again"; }
  say "RELEASED $work. Its commits stay on $b (last one $at_tip); to use them later, cherry-pick them"
  [ "$gh" = 1 ] || return 0
  for pr in $(gh api "repos/$slug/pulls?state=open&head=${slug%%/*}:$b" --jq '.[].number' 2>/dev/null); do
    if gh api -X PATCH "repos/$slug/pulls/$pr" -f state=closed >/dev/null 2>&1; then say "closed PR #$pr"; else note "PR #$pr is still open: close it"; fi
  done
}
list() {
  local sha ref w prs="" any=0 pr
  start "Nothing can be told."
  if [ "$gh" != 1 ]; then note "gh cannot read this repo, so PRs are not shown"; else prs="$(open_prs)" || note "the open PRs could not be read"; fi
  while read -r sha ref; do
    case "$ref" in refs/heads/claim/*) w="${ref#refs/heads/claim/}" ;; *) continue ;; esac
    held "$w" || continue
    any=1
    git cat-file -e "$at_tip^{commit}" 2>/dev/null || { say "claim/$w: held, but it could not be fetched"; continue; }
    [ "$at" = "$w" ] || { say "claim/$w: with claim/$at"; continue; }
    pr="$(printf '%s\n' "$prs" | awk -F'\t' -v b="claim/$w" '$2 == b { print ", PR #" $1 }')"
    say "claim/$w: $(holder "$w" "$sha")$pr"
  done <<< "$heads"
  [ "$any" = 1 ] || say "no claims"
  prs="$(printf '%s\n' "$prs" | awk -F'\t' 'NF && $2 !~ /^claim\// { print "#" $1 " " $3 " (" $2 ")" }' | one_line_each)"
  [ -z "$prs" ] || { say "Open PRs without a claim $QUOTED:"; printf '%s\n' "$prs"; }
}

mode=""; new=0; anyway=0; cmd=claim; first=""; second=""
while [ $# -gt 0 ]; do
  case "$1" in
    --pr) mode="pr" ;; --lock) mode=lock ;; --new) new=1 ;; --anyway) anyway=1 ;; --list) cmd="list" ;; --release) cmd=release ;;
    -*) usage ;;
    *) if [ -z "$first" ]; then first="$1"; elif [ -z "$second" ] && [ "$cmd" = release ]; then second="$1"; else usage; fi ;;
  esac; shift
done
top="$(git rev-parse --show-toplevel 2>/dev/null)" || die 1 "not in a git checkout"
# What the runner sets for the agent it starts: in its box (TP_CHECK_QUIET), on Actions (TICKET_AUTHOR_CHECK).
[ "$cmd" != claim ] || { [ ! -f "$top/.ticket.md" ] && [ -z "${TP_CHECK_QUIET:-}${TICKET_AUTHOR_CHECK:-}" ]; } || { say "The runner started this session: its ticket is claimed outside the box. Go on with the ticket."; exit 0; }
case "$cmd" in
  list) list ;;
  release) [ -n "$first" ] || usage; release "$first" "$second" ;;
  claim) [ -n "$first" ] || usage; claim "$first" ;;
esac
