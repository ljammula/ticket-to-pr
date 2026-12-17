#!/usr/bin/env bash
# The planning phase: before code, an agent writes a plan with HumanLayer's rpi skill (vendored in
# local/vendor/rpi). Every ticket gets one unless it says "plan: skip", and every plan waits in the
# repo's backlog/plans/<ticket id>/ (uncommitted, gitignored) for the person at this Mac:
# run.sh --approve builds it. With --plan-pr it waits in a draft PR until someone adds the
# plan-approved label. A ticket that says "plan: auto" is built straight away, unless its plan
# touches a path listed in the repo's .ticket-to-pr/plan-paths.
# The agent reads and writes the plan in .agents/artifacts/<id> (plan_dir); the runner moves it
# to backlog/plans/<id> (PLANS) in your checkout and in a plan PR, so agents never write under
# backlog/, which stays protected. A build never commits a plan: it stays in backlog/plans/<id>/,
# gitignored, with built.md saying where the code went.
# Sourced by run.sh, never run.

PLAN_LABEL=plan-approved
PLAN_MARK='<!-- ticket-to-pr'   # starts the runner's own comments, so they are never read as feedback

plan_dir() { printf '.agents/artifacts/%s' "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; }  # plan_dir <tid>

# plan_mode <ticket>: review (the default: wait for a person), auto (wait only when the plan touches
# a risky path) or skip (no plan). "false" and "no" mean skip; anything else, or no field, is review.
plan_mode() {
  case "$(field plan "$1" | sed 's/[[:space:]]*#.*//' | tr '[:upper:]' '[:lower:]')" in
    skip|false|no) echo skip ;; auto) echo auto ;; *) echo review ;;
  esac
}

# risky_files <patterns file>: the paths on stdin that match a pattern (one shell glob per line,
# where * also matches /; blank lines and # comments ignored).
risky_files() {
  local f g
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    while IFS= read -r g; do
      case "$g" in ''|'#'*) continue ;; esac
      # shellcheck disable=SC2053  # $g is a glob on purpose
      if [[ $f == $g ]]; then printf '%s\n' "$f"; break; fi
    done < "$1"
  done
}

PLANS=backlog/plans   # where plans live in a repo: one folder per ticket id

# plan_waiting <repo> <tid>: a plan is waiting for review in the checkout (there, not committed, not built).
plan_waiting() {
  [ -d "$1/$PLANS/$2" ] && [ ! -f "$1/$PLANS/$2/built.md" ] &&
    [ -z "$(git -C "$1" ls-files -- "$PLANS/$2" 2>/dev/null)" ]
}

# plan_protected <files list>: the files in the plan's list that the guard protects (guard.sh's PROTECTED).
plan_protected() { [ ! -s "$1" ] || grep -E "$PROTECTED" "$1" || true; }

# plan_protected_stop <tid> <protected files> <dir>: the line that ends a run whose plan needs a person.
plan_protected_stop() {
  printf 'NOT DONE %s: the plan changes protected paths (%s): a person makes this change; the plan is in %s' \
    "$1" "$(printf '%s\n' "$2" | paste -sd, - | sed 's/,/, /g')" "$3"
}

# drop_links <dir>: the symlinks in a copy of the agent's plan folder go: read later on this Mac,
# one would lead to a file outside the plan.
drop_links() { find "$1" -type l -exec rm -f {} +; }

save_plan() {  # save_plan <work> <plan dir> <run> <dest>: the agent's plan, into the checkout
  rm -rf "$4"; mkdir -p "$(dirname "$4")"; cp -R "$1/$2" "$4"; drop_links "$4"
  if [ -s "$3/plan-files" ]; then cp "$3/plan-files" "$4/plan-files"; fi
  if [ -s "$3/plan-summary.md" ]; then cp "$3/plan-summary.md" "$4/summary.md"; fi
}

# plan_out <work> <tid> <plan dir>: move the agent's plan to backlog/plans/<tid> and stage it there.
plan_out() {
  [ -d "$1/$3" ] || return 0
  git -C "$1" rm -rq --cached --ignore-unmatch -- "$3" >/dev/null
  rm -rf "${1:?}/$PLANS/$2"; mkdir -p "$1/$PLANS"; mv "$1/$3" "$1/$PLANS/$2"; drop_links "$1/$PLANS/$2"
  git -C "$1" add -f -- "$PLANS/$2"   # -f: backlog/plans is gitignored for waiting plans
}

# plan_keep <work> <tid> <plan dir>: keep the plan out of the build's commit (a plan PR's copy
# comes off its branch too).
plan_keep() { git -C "$1" rm -rq --cached --ignore-unmatch -- "$3" "$PLANS/$2" >/dev/null; }

# plan_built <work> <plan dir> <dest> <where>: the plan as built, into the checkout's
# backlog/plans/<id> (gitignored), keeping your feedback and the summary, with built.md naming
# where the code went, so the plan no longer counts as waiting.
plan_built() {
  local tmp f; tmp="$(mktemp -d)"
  # The build agent had the plan folder: take it only while no symlink leads it out of the work tree.
  if [ "$(cd "$1/$2" 2>/dev/null && pwd -P)" = "$(cd "$1" && pwd -P)/$2" ]; then cp -R "$1/$2" "$tmp/plan"; drop_links "$tmp/plan"
  else say "the plan folder $2 leads out of the work tree: not kept"; mkdir "$tmp/plan"; fi
  for f in "$3"/feedback*.md "$3/summary.md"; do [ ! -f "$f" ] || [ -L "$f" ] || cp "$f" "$tmp/plan/"; done
  rm -rf "$3"; mkdir -p "$(dirname "$3")"; mv "$tmp/plan" "$3"; rmdir "$tmp"
  printf 'Built: %s\n' "$4" > "$3/built.md"
}

plan_note() {  # plan_note <plan pr> <reviewed>: the build PR's line about its plan
  if [ -n "$1" ]; then echo "Plan: reviewed in this PR, in its earlier commits; the build took it off the branch."
  elif [ "$2" = 1 ]; then echo "Plan: reviewed and approved before the build; on the author's machine, not committed."
  else echo "Plan: not reviewed (no risky path); on the author's machine, not committed."; fi
}

# plan_in <work> <tid> <plan dir>: a plan PR's plan back where the agent reads it.
plan_in() {
  [ -d "$1/$PLANS/$2" ] || return 0
  mkdir -p "$(dirname "$1/$3")"; rm -rf "${1:?}/$3"; mv "$1/$PLANS/$2" "$1/$3"
}

# plan_next <saved> <repo> <ticket> <tid>: what the person can do with a waiting plan. From the repo,
# with the command on PATH, as `ticket-to-pr ... <tid>`; elsewhere as the full run.sh command.
plan_next() {
  local dir="$1/" me="$HERE/run.sh" t="$2 $3" top
  top="$(git rev-parse --show-toplevel 2>/dev/null)" && top="$(cd "$top" && pwd -P)"
  if [ "$top" = "$2" ] && command -v ticket-to-pr >/dev/null; then
    dir="${1#"$2"/}/"; me="ticket-to-pr"
    t="$3"; [ "$(find_ticket "$2" "$4" 2>/dev/null)" != "$3" ] || t="$4"
  fi
  [ ! -s "$1/summary.md" ] || { echo; cat "$1/summary.md"; } >&2
  cat >&2 <<EOF

Read and edit the plan: $dir
  Build it:        $me --approve $t
  Change it:       write feedback.md there, then $me $t
  Coworker review: $me --plan-pr $t   (a draft PR with the plan)
EOF
}

rpi_in() { rm -rf "$1/.ticket-rpi"; cp -R "$HERE/vendor/rpi" "$1/.ticket-rpi"; }  # rpi_in <work>
rpi_out() { rm -rf "$1/.ticket-rpi"; }

UNATTENDED="You run unattended: nobody will answer questions. Where a step says to ask the user, interview them or wait for approval, write the question in the document (under Design Questions where the template has them) with its options and your recommendation, go on with your recommendation, and keep going to the end."

plan_prompt() {  # plan_prompt <ticket> <plan dir>
  printf '%s' "Plan the ticket in $1; write no code. Read .ticket-rpi/SKILL.md: \$SKILLBASE is .ticket-rpi and the task directory is $2. Follow AGENTS.md and the repo's own instruction files where they exist (CLAUDE.md, .github/copilot-instructions.md, README.md); the rules in this prompt still hold. You own this codebase and will maintain it: prefer designs that reuse, extend or remove existing code over adding new code, and say in the design discussion what you reuse. If the ticket has a \"How we'll know it worked\" section, the outline ends with how that is checked. Run these rpi steps in order, each to the end: create-research-questions, create-research, create-design-discussion, create-structure-outline. $UNATTENDED Change no file outside $2. You have no API keys or secrets here, by design. Last, write .ticket-plan-files in the repository root: one repository path per line for every file the outline creates or changes. Write .ticket-summary.md in the repository root: at most 8 lines, the approach and each open design question with your recommendation."
}

revise_prompt() {  # revise_prompt <ticket> <plan dir>
  printf '%s' "The plan for the ticket in $1 is in $2 and has review comments in .ticket-plan-feedback.md. Read .ticket-rpi/SKILL.md (\$SKILLBASE is .ticket-rpi) and apply the comments with the rpi steps iterate-design-discussion and then iterate-structure-outline. A reviewer's answer settles its design question: move it to Resolved Design Questions. $UNATTENDED Write no code and change no file outside $2. Rewrite .ticket-plan-files and .ticket-summary.md in the repository root as before."
}

build_with_plan() {  # build_with_plan <plan dir>: added to the build prompt when a plan exists
  printf '%s' " An agreed plan is in $1: implement it by following .ticket-rpi/references/implement-outline/process.md (\$SKILLBASE is .ticket-rpi), phase by phase. $UNATTENDED Reviewer comments in .ticket-plan-feedback.md, if present, override the documents. If the plan turns out wrong, change the plan documents to match what you built and say why in .ticket-summary.md."
}

# plan_only <work> <base> <plan dir>: the planning session changed nothing outside the plan.
plan_only() {
  local bad
  bad="$(git -C "$1" add -A && git -C "$1" diff --cached --name-only "$2" | grep -v "^$3/" || true)"
  git -C "$1" reset -q
  [ -z "$bad" ] || { say "the planning session changed files outside $3: $bad"; return 1; }
  [ -n "$(find "$1/$3" -name '*structure-outline*.md' 2>/dev/null)" ] || { say "the planning session wrote no outline in $3"; return 1; }
}

# The open plan PR for a branch in this repo (never a fork's), as
# "number<TAB>url<TAB>approved(0|1)<TAB>built(0|1)", or nothing. A plan PR's title starts with
# "Plan: " until its code is pushed; then it is built.
plan_pr() {  # plan_pr <work> <branch>
  (cd "$1" && gh pr list --head "$2" --state open --json number,url,labels,title,isCrossRepository \
     --jq "[.[] | select(.isCrossRepository | not)][0] | select(.) | [.number, .url,
           ([.labels[].name] | index(\"$PLAN_LABEL\") != null | if . then 1 else 0 end),
           (.title | startswith(\"Plan: \") | if . then 0 else 1 end)] | @tsv")
}

# plan_seen <work> <pr>: when the runner last read the PR's comments (its "seen" marker), or 1970.
plan_seen() {
  local repo; repo="$(cd "$1" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
  gh api --paginate "repos/$repo/issues/$2/comments" \
    --jq '.[] | .body | capture("<!-- ticket-to-pr seen=(?<t>[0-9TZ:-]+) -->")? | .t' 2>/dev/null \
    | sort | tail -1 | grep . || echo 1970-01-01T00:00:00Z
}

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# plan_writers <repo> <login>...: the logins that can write to the repo (admin, maintain, write).
plan_writers() {
  local repo="$1" u p; shift
  for u in "$@"; do
    p="$(gh api "repos/$repo/collaborators/$u/permission" --jq .permission 2>/dev/null || true)"
    case "$p" in admin|maintain|write) printf '%s\n' "$u" ;; esac
  done
}

# plan_feedback <work> <pr> <since>: comments on the PR newer than <since> (ISO time), from people
# who can write to the repo, as markdown on stdout. Nobody else's comments are passed: they reach
# an agent that runs unattended. The runner's own comments are skipped.
plan_feedback() {
  local work="$1" pr="$2" since="$3" repo all writers
  repo="$(cd "$work" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
  local norm='{user: .user.login, at: (.created_at // .submitted_at), body: (.body // ""), path, line: (.line // .original_line)}'
  all="$( {
    gh api --paginate "repos/$repo/pulls/$pr/comments" --jq ".[] | $norm | .kind = \"inline\""
    gh api --paginate "repos/$repo/pulls/$pr/reviews" --jq ".[] | $norm | .kind = \"review\""
    gh api --paginate "repos/$repo/issues/$pr/comments" --jq ".[] | $norm | .kind = \"comment\""
  } 2>/dev/null | jq -c --arg since "$since" --arg mark "$PLAN_MARK" \
      'select(.at > $since and .body != "" and (.body | startswith($mark) | not))' )"
  [ -n "$all" ] || return 0
  # shellcheck disable=SC2046  # one login per word
  writers="$(plan_writers "$repo" $(printf '%s\n' "$all" | jq -r .user | sort -u) | jq -R . | jq -sc .)"
  printf '%s\n' "$all" | jq -r --argjson ok "$writers" 'select(.user as $u | $ok | index($u)) |
    if .kind == "inline" then "### On `\(.path)` line \(.line) (\(.user))\n\n\(.body)\n"
    elif .kind == "review" then "### Review (\(.user))\n\n\(.body)\n"
    else "### Comment (\(.user))\n\n\(.body)\n" end'
}

ensure_plan_label() {  # ensure_plan_label <work>
  (cd "$1" && gh label list --search "$PLAN_LABEL" --json name --jq '.[].name' | grep -qx "$PLAN_LABEL") ||
    (cd "$1" && gh label create "$PLAN_LABEL" --color 0E8A16 \
       --description "ticket-to-pr: build this plan on the next run" >/dev/null 2>&1) || true
}

plan_parts() {  # plan_parts <parts dir> <ticket> <in_repo> <tid> <summary> <agent> <risky>: see prbody.sh
  local d="$1" ticket="$2" in_repo="$3" tid="$4" summary="$5" agent="$6" risky="$7"
  mkdir -p "$d"
  if [ -n "$in_repo" ]; then echo "Plan for \`$in_repo\` · agent: $agent"
  else echo "Plan for a ticket not in the repo · agent: $agent"; echo; echo '<details><summary>Ticket</summary>'; echo; cat "$ticket"; echo; echo '</details>'; fi > "$d/ticket"
  {
    if [ -s "$summary" ]; then cat "$summary"; else echo "_The agent wrote no summary._"; fi
    echo
    echo "**No code yet.** Read the design discussion and the outline in \`$PLANS/$tid/\`."
    echo
    echo "- To change the plan: comment on it (inline or here), then run the ticket again; the plan is revised."
    echo "- To build it: add the \`$PLAN_LABEL\` label, then run the ticket again. The code lands on this PR."
  } > "$d/summary"
  closes "$ticket" > "$d/closes"
  [ -z "$risky" ] || echo "Needs review because: $(echo "$risky" | paste -sd, - | sed 's/,/, /g')." > "$d/note"
}
