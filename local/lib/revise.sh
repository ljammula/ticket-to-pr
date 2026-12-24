#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # work_ticket's locals (run.sh), which a helper shares in bash
# Revising a ticket's PR (ticket-to-pr --revise <ticket>): a person reviewed the PR and commented; the
# agent gets the comments and the PR's code, and what it changes goes through the same box, guard, gate
# and checks as a first build, over the whole PR, then onto the PR's branch as one more commit.
# Only comments from people who can write to the repo reach the agent (pr_comments, plan.sh), each once:
# the runner's reply on the PR names the newest it has read (plan_seen).
# When the default branch has moved since the PR was branched, the revision brings it in, as a merge
# commit on the PR's branch (never a rebase, never a force-push): git merge-tree makes the merged tree,
# with no host git config (so no merge driver runs; a PR that changed a .gitattributes is not revised, see
# revise_attrs, so the host's own filters, such as LFS, can run everywhere else); a clean one goes to the agent as it is, a conflicting
# one with its markers and the files named in the prompt. The default's tip is then the base, so the guard,
# the gate, red on base and the review judge the change against it, and nothing from the default branch is
# the agent's. A conflict marker left in a file that conflicted refuses the change (revise_markers). With
# no new comment, a conflict alone still runs the agent. The merge commit is made at publish (MERGE_HEAD).
# A file git makes up for a clash (f~refs_tp_pr) is dropped at bring-in and again before the guard ($run/made-up). A
# resolution equal to the default's own tree ends ANSWERED, nothing left to add. A PR that still conflicts when a run ends (pr_conflicts) is said so: last line, PR body, status.
# Sourced by run.sh, never run.

REVISE=0   # 1: --revise

# code_prs <work> <slug>: the ticket's open PRs that carry code, one a line: number, url, branch. By the
# branch names the runner gives them: ticket/<slug>-<agent>-<stamp>, or the plan PR's once it is built.
code_prs() {
  (cd "$1" && gh pr list --state open --limit 500 --json number,url,headRefName,title,isCrossRepository --jq ".[]
    | select((.isCrossRepository | not) and (.title | startswith(\"Plan: \") | not))
    | select(.headRefName | test(\"^ticket/$2-(plan|[a-z0-9]+-([0-9]{8}-[0-9]{6}-)?[0-9]+)\$\"))
    | [.number, .url, .headRefName] | @tsv")
}

# revise_merge <work> <head> <tip>: merge the two without a work tree or any host config; prints the merged
# tree, then the files that conflict, one a line. Returns 0 clean, 1 with conflicts, 2 when git could not.
revise_merge() {
  local out rc=0
  out="$(revise_git -C "$1" merge-tree -z --write-tree --name-only --no-messages "$2" "$3" 2>/dev/null | tr '\0' '\n')" || rc=$?
  [ "$rc" -le 1 ] && [ -n "$out" ] || return 2
  printf '%s\n' "$out"; return "$rc"
}

# pr_conflicts <work> <head> <default>: the files a PR's head conflicts with the default branch's tip in
# (fetched again), one a line; nothing when it merges or git could not tell.
pr_conflicts() {
  local out rc=0
  git -C "$1" fetch -q origin "+refs/heads/$3:refs/remotes/origin/$3" 2>/dev/null || return 0
  out="$(revise_merge "$1" "$2" "refs/remotes/origin/$3")" || rc=$?
  [ "$rc" = 1 ] && printf '%s\n' "$out" | tail -n +2
  return 0
}

# A conflict marker line: seven or more < or > (a .gitattributes conflict-marker-size makes them longer), then a space or the end.
# A line may end in a carriage return (a file with Windows line endings).
REVISE_MARKER='^(<{7,}|>{7,})( |'$'\r''?$)'
REVISE_SEP='^={7,}'$'\r''?$'

# revise_eqs <work> <rev> <file>: how many lines of <file> at <rev> are a conflict marker's separator.
revise_eqs() { git -C "$1" show "$2:$3" 2>/dev/null | LC_ALL=C grep -acE "$REVISE_SEP" || true; }

# revise_markers <work> <tree> <files> <marked> <tip>: a conflict marker left in any of <files> (one a line) in <tree>,
# or more separator lines (=======) than the two sides had together in one of <marked>, those that held markers
# (the PR's count plus the default branch's, less the merge base's): each such
# file is named, and the call fails.
revise_markers() {
  local f bad="" allowed mb
  mb="$(git -C "$1" merge-base refs/tp/pr "$5" 2>/dev/null || true)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if git -C "$1" show "$2:$f" 2>/dev/null | LC_ALL=C has_line "$REVISE_MARKER"; then bad="$bad $f"; fi
  done < "$3"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case " $bad " in *" $f "*) continue ;; esac
    allowed=$(( $(revise_eqs "$1" refs/tp/pr "$f") + $(revise_eqs "$1" "$5" "$f") ))
    [ -z "$mb" ] || allowed=$(( allowed - $(revise_eqs "$1" "$mb" "$f") ))
    [ "$(revise_eqs "$1" "$2" "$f")" -le "$allowed" ] || bad="$bad $f"
  done < "$4"
  [ -z "$bad" ] || { echo "a conflict marker (<<<<<<<, ======= or >>>>>>>) is left in:$bad. Resolve the conflict with the default branch: keep what both sides meant, and leave no marker."; return 1; }
}

# revise_attrs <work> <rev>: the .gitattributes files (any depth, any letter case) of <rev>, from its objects alone:
# mode, blob and name, one a line.
# Fails when git or the sort does.
revise_attrs() {
  local out; out="$(attrs_in_tree "$1" "$2")" || return 1
  [ -z "$out" ] || printf '%s\n' "$out" | LC_ALL=C sort
}

# revise_git <args>: git with none of the host's config (no merge driver of it runs): for merge-tree only.
revise_git() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }

# revise_kind <work> <rev> <file>: what <file> is at <rev>: file, link or folder; nothing when it is not there.
revise_kind() {
  case "$(git -C "$1" ls-tree "$2" -- "$3" 2>/dev/null | cut -c1-6)" in
    120000) echo link ;; 040000) echo folder ;; 16*) echo submodule ;; ?*) echo file ;; esac
}

# revise_moved <work> <base> <side> <file>: where <side> moved <file> to since <base>; nothing when it did not.
revise_moved() {
  git -C "$1" diff --name-status -z -M "$2" "$3" 2>/dev/null | tr '\0' '\n' | awk -v f="$4" '
    need == 0 { st = $0; need = (st ~ /^[RC]/) ? 2 : 1; k = 0; next }
    { k++; if (k == 1) from = $0; else to = $0
      if (k == need) { if (st ~ /^R/ && from == f) { print to; exit } need = 0 } }'
}

# revise_side <work> <base> <side> <file>: what a side did to <file> since <base>, as the end of a sentence:
# kept it, does not have it under this name, deleted it, renamed it to X, added a file (link, folder), changed it.
revise_side() {
  local b s to
  b="$(git -C "$1" rev-parse -q --verify "$2:$4" 2>/dev/null)" || b=""
  s="$(git -C "$1" rev-parse -q --verify "$3:$4" 2>/dev/null)" || s=""
  if [ -z "$b" ] && [ -z "$s" ]; then echo "does not have it under this name"   # a new name of the other side's rename, or a folder's
  elif [ "$b" = "$s" ]; then echo "kept it"
  elif [ -z "$s" ]; then
    to="$(revise_moved "$1" "$2" "$3" "$4")"
    if [ -n "$to" ]; then echo "renamed it to $(code_span "$to")"; else echo "deleted it"; fi
  elif [ -z "$b" ]; then echo "added a $(revise_kind "$1" "$3" "$4")"
  else echo "changed it"; fi
}

# revise_names <work> <rev>...: the files of each <rev>, one a line, sorted.
revise_names() {
  local r
  for r in "${@:2}"; do git -C "$1" ls-tree -r -z --name-only "$r" | tr '\0' '\n'; done | LC_ALL=C sort -u
}

# revise_made_up <work> <tree> <head> <tip>: the files of the merged <tree> that neither side has, named as git names its
# own (f~refs_tp_pr, or f~<the tip's full id>, each with an optional _<number>) for a clash at f: f is in <tree> too, or
# git made two of them (a link against a submodule). Any other name is a side's, a renamed folder's new files included,
# so it stays; so does a file really named like that when it is alone (git lists a folder's moved files as conflicts
# too, so its list cannot tell).
revise_made_up() {
  local id f st all; id="$(git -C "$1" rev-parse "$4^{commit}")"
  all="$(LC_ALL=C comm -23 <(revise_names "$1" "$2") <(revise_names "$1" "$3" "$4") | grep -E -- "~(refs_tp_pr|$id)(_[0-9]+)?\$" || true)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    st="$(printf '%s' "$f" | sed -E "s/~(refs_tp_pr|$id)(_[0-9]+)?\$//")"
    if git -C "$1" rev-parse -q --verify "$2:$st" >/dev/null 2>&1 || [ "$(printf '%s\n' "$all" | sed -E "s/~(refs_tp_pr|$id)(_[0-9]+)?\$//" | grep -cxF -- "$st")" -gt 1 ]; then printf '%s\n' "$f"; fi
  done <<<"$all"
}

# revise_drop <work> <names>: those files (one a line) out of the work tree and the index.
revise_drop() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    box_rm "$1" "$f" || true; git -C "$1" rm -rq --cached --ignore-unmatch -- "$f" 2>/dev/null || true
  done < "$2"
}

# revise_conflicts <conflicts> <made-up>: the conflicting files, a made-up one (f~refs_tp_pr) named as the file it came
# from (f), each once.
revise_conflicts() {
  local f
  while IFS= read -r f; do
    if grep -qxF -- "$f" "$2"; then printf '%s\n' "${f%\~*}"; else printf '%s\n' "$f"; fi
  done < "$1" | awk '!seen[$0]++'
}

# revise_unmarked <work> <head> <tip> <tree> <files>: the conflicting files (one a line) that hold no marker in
# <tree> (one side deleted what the other changed, a binary file, a link): one line each, with what each side did.
revise_unmarked() {
  local f mb
  mb="$(git -C "$1" merge-base "$2" "$3")" || return 0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    ! git -C "$1" show "$4:$f" 2>/dev/null | LC_ALL=C has_line "$REVISE_MARKER" || continue
    printf '%s: the PR %s, the default branch %s\n' "$f" "$(revise_side "$1" "$mb" "$2" "$f")" "$(revise_side "$1" "$mb" "$3" "$f")"
  done < "$5"
}

# revise_bring_in: the default's tip is not in the PR: merge it in (revise_merge), the merged tree into the work
# folder, and the tip the base. Sets base, merge_tip and $run/conflicts (work_ticket's).
revise_bring_in() {
  local out rc=0 tip f
  tip="$(git -C "$work" rev-parse "refs/remotes/origin/$default")" || return 1
  out="$(revise_merge "$work" refs/tp/pr "$tip")" || rc=$?
  [ "$rc" -le 1 ] || return 1
  git -C "$work" read-tree -u --reset "$(printf '%s\n' "$out" | head -1)" || return 1
  # A file git made up for a clash is dropped, and its conflict named by the file it came from.
  printf '%s\n' "$out" | tail -n +2 > "$run/conflicts.raw"
  revise_made_up "$work" "$(printf '%s\n' "$out" | head -1)" refs/tp/pr "$tip" > "$run/made-up"
  # A link against a submodule: dropping the made-up one would drop the submodule, or the link: a person decides.
  while IFS= read -r f; do
    [ -n "$f" ] && [ "$(revise_kind "$work" "$(printf '%s\n' "$out" | head -1)" "$f")" = submodule ] || continue
    say "a submodule clashes with a file, link or folder ($(code_span "${f%\~*}")): a person has to finish this PR"; return 3
  done < "$run/made-up"
  revise_drop "$work" "$run/made-up"
  revise_conflicts "$run/conflicts.raw" "$run/made-up" > "$run/conflicts"
  revise_unmarked "$work" refs/tp/pr "$tip" "$(printf '%s\n' "$out" | head -1)" "$run/conflicts" > "$run/unmarked"
  # The files that hold markers: the rest of the conflicts.
  sed 's/: the PR .*, the default branch .*$//' "$run/unmarked" > "$run/unmarked.names"; grep -vxF -f "$run/unmarked.names" "$run/conflicts" > "$run/marked" || true
  base="$tip"; merge_tip="$tip"
  say "$default has moved: merged into the PR$([ -s "$run/conflicts" ] && echo ", with conflicts in $(paste -sd' ' "$run/conflicts" | term_text)")"
}

# ticket_revise: ticket_plan's place in work_ticket: the ticket's PR checked out, its new comments in
# .ticket-plan-feedback.md for the build, and ppr, purl and pbranch set, so ticket_publish updates that PR.
ticket_revise() {
  local prs n rc pattrs battrs
  prs="$(code_prs "$work" "$slug")" || { end_run; ticket_end not-done "$tid: could not list the repo's open PRs"; return 1; }
  n="$(printf '%s\n' "$prs" | grep -c . || true)"
  if [ "$n" != 1 ]; then
    end_run; ticket_end not-done "$tid: --revise takes one open PR of the ticket, and it has $n$([ "$n" = 0 ] || printf ' (close all but one): %s' "$(printf '%s\n' "$prs" | cut -f2 | paste -sd' ' -)")"; return 1
  fi
  IFS=$'\t' read -r ppr purl pbranch <<< "$prs"
  record_pr "$purl"
  REPRO_ON=off   # its tests are written before a first build
  { git -C "$work" fetch -q origin "+refs/heads/$pbranch:refs/tp/pr" &&
    base="$(git -C "$work" merge-base refs/tp/pr "origin/$default")"; } \
    || { end_run; ticket_end not-done "$tid: could not fetch $pbranch"; return 1; }
  # Before its files are checked out, with your git config (a filter of yours, LFS, runs on them): a PR that
  # changed a .gitattributes could name a filter of that config, so a person finishes it (the guard refuses it too).
  if pattrs="$(revise_attrs "$work" refs/tp/pr)"; then battrs="$(revise_attrs "$work" "$base")" || pattrs=FAILED; else pattrs=FAILED; fi
  [ "$pattrs" != FAILED ] || { end_run; ticket_end not-done "$tid: could not read the .gitattributes files of $pbranch and its base"; return 1; }
  if [ "$pattrs" != "$battrs" ]; then
    end_run; ticket_end not-done "$tid: $purl changed a .gitattributes, which the runner will not check out with your git config: a person has to finish this PR"; return 1
  fi
  git -C "$work" checkout -q --detach refs/tp/pr || { end_run; ticket_end not-done "$tid: could not check out $pbranch"; return 1; }
  : > "$run/conflicts"; : > "$run/unmarked"
  if [ "$base" != "$(git -C "$work" rev-parse "refs/remotes/origin/$default")" ]; then
    revise_bring_in || { rc=$?; end_run
      if [ "$rc" = 3 ]; then ticket_end not-done "$tid: a submodule on one side of $default and $purl clashes with a file, link or folder on the other: a person has to finish this PR"
      else ticket_end not-done "$tid: could not bring $default into $pbranch"; fi
      return 1; }
  fi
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
  if [ ! -s "$work/.ticket-plan-feedback.md" ] && [ -s "$run/conflicts" ]; then
    echo "No new comment; the PR conflicts with $default (see the prompt)." > "$work/.ticket-plan-feedback.md"; : > "$run/no-comment"
  fi
  if [ ! -s "$work/.ticket-plan-feedback.md" ]; then
    end_run; ticket_end no-comments "$tid: $purl has no new comment from someone who can write to the repo"; return 1
  fi
  cp "$work/.ticket-plan-feedback.md" "$run/feedback.md"
  say "revising $purl from its comments ($run/feedback.md)"
}

# revise_prompt_part: added to the build prompt.
revise_prompt_part() {
  [ "$REVISE" = 1 ] || return 0
  if [ -n "$merge_tip" ]; then
    printf '%s' " The default branch ($default) was merged into the PR's code in the working tree."
    if [ -s "$run/conflicts" ]; then
      printf '%s' " These files conflict: $(paste -sd' ' "$run/conflicts"). Where one holds conflict markers (<<<<<<<, =======, >>>>>>>), resolve it: keep what both sides meant, remove every marker, and make the code fit what the default branch changed."
      if [ -s "$run/unmarked" ]; then
        printf '%s' " These conflict with no marker, so decide each by hand (the working tree holds one side's version; delete or keep the file as the comments and the code need): $(paste -sd';' "$run/unmarked")."
      fi
    fi
  fi
  printf '%s' " This ticket was already built: its change is in the working tree (the commits since $base), and a person reviewed it. Their comments are in .ticket-plan-feedback.md. Do what each comment asks, with a test where it changes behavior, and change nothing else. Where a comment asks a question, or is wrong, answer it instead of changing code. In .ticket-summary.md say, for each comment, what you did or your answer."
}

# revise_answer: a revision whose comments needed no change of code: the agent's answer on the PR ends it.
revise_answer() {
  revise_reply || return 1
  # The default branch is in, and the PR's tree is its tree: the PR adds nothing to it.
  if [ -n "${merge_tip:-}" ]; then
    ticket_end answered "$tid after ${mins} min: the PR has nothing left to add to $default; a person can close $purl"
    return
  fi
  ticket_end answered "$tid after ${mins} min: the comments needed no change of code; the agent's answer is on $purl"
}

# revise_reply: what the agent did for the comments, or its answer, on the PR, marked with when they were read.
revise_reply() {
  local l
  { echo "<!-- ticket-to-pr seen=$seen -->"
    if [ "$why" = no-change ] && [ -n "${merge_tip:-}" ]; then echo "Read the comments. The PR has nothing left to add to $default: what it changed is already there, or was resolved to $default's version. A person can close it."
    elif [ "$why" = no-change ]; then echo "Read the comments; the code did not change."
    elif [ -e "$run/no-comment" ]; then echo "No new comment; brought $default into the PR. The guard and the gate passed on the whole change."
    else echo "Revised from the comments since the last version. The guard and the gate passed on the whole change."; fi
    # GitHub takes 65,536 characters; a reply it refuses would leave the comments unread.
    if [ -s "$run/unmarked" ]; then
      echo; echo "The default branch conflicted with the PR in files with no conflict marker, which the guard cannot check; please read how each ended:"
      while IFS= read -r l; do printf -- '- %s%s\n' "$(code_span "${l%: the PR *}")" "${l#"${l%: the PR *}"}"; done < "$run/unmarked"
    fi
    echo; [ ! -s "$run/summary.md" ] || { head -c 20000 "$run/summary.md" | iconv -c -f utf-8 -t utf-8 > "$run/reply.md"; inert "$run/reply.md"; }; } > "$run/comment.md"
  if leak_stop "$run/comment.md"; then return 1; fi
  (cd "$work" && gh pr comment "$ppr" --body-file "$run/comment.md" >/dev/null) \
    || say "TP-NOTE: could not reply on $purl; the next --revise will read the same comments again"
}
