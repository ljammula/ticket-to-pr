#!/usr/bin/env bash
# Work markdown tickets on this Mac, one at a time, and open a PR for each that passes the gate.
# get.sh --local installs it as the command ticket-to-pr. From inside the repo:
#
#   ticket-to-pr T-001 [T-002...]          work these tickets (an id finds backlog/<id>-*.md)
#   ticket-to-pr --approve T-001           build a plan you have reviewed
#   ticket-to-pr --plan-pr T-001           put the plan in a draft PR, for a coworker
#   ticket-to-pr --gate-only               run the repo's gate in the box, as tickets do
#                                          (working tree as it is, compose services up); for installs
#   ticket-to-pr doctor                    is this Mac and this repo ready? changes nothing
#   ticket-to-pr login --agent <name> ...  sign an agent in, for one that has no login of its own
#                                          (copilot: local/agents/copilot.sh)
#   ticket-to-pr prune --days N [--check] remove run folders older than N days (--check: only list)
#   ticket-to-pr update [--check]          update the kit, then this repo's kit files (install.sh --update)
#   ticket-to-pr uninstall [--check]       take the kit out of this repo (install.sh --uninstall)
#   options: --agent <name> --model <model> --no-pr --rebuild
#   defaults: TP_AGENT (else claude) and TP_MODEL, e.g. in your shell profile
#
# Long form, from anywhere: local/run.sh [options] <repo-dir> <ticket.md or id>...
#
# First, once per run: the gate on that default branch, in the box, before any agent (a pass is
# remembered for the commit and image). If it fails, no agent starts and the run exits 1.
# For each ticket:
#   1. a fresh clone of <repo-dir> at its default branch (origin's, after a fetch), with the kit:
#      the repo's local kit (.ticket-to-pr/kit/, copied in and never committed), or the one
#      committed on that branch
#   2. a plan, unless the ticket says "plan: skip": an agent writes one (HumanLayer's rpi,
#      local/vendor/rpi) and no code. The plan is saved in the repo's backlog/plans/<ticket id>/
#      (uncommitted, gitignored) and the run stops: edit it there, then --approve builds it, or notes in its feedback.md and a plain
#      rerun revise it. --plan-pr opens a draft PR with it instead; then PR comments revise it and
#      the plan-approved label builds it. A ticket that says "plan: auto" is built straight away,
#      unless its plan touches a path in .ticket-to-pr/plan-paths. A plan that changes a protected
#      path (guard.sh) ends the run NOT DONE, before any build: a person makes that change. The code PR never
#      carries a plan: it stays in backlog/plans/<ticket id>/, gitignored, marked built.
#   3. the agent works it in a container that sees only that clone: no keys, no home folder,
#      no host environment, no docker socket, and not the clone's .git (a scratch one stands in)
#   4. guard: no protected path changed, no test deleted or skipped
#   5. the gate, scripts/check.sh, in the same kind of container, still with no keys;
#      on a failure the agent gets the log and one more try
#   6. push a branch and open a PR (on this Mac, with your git and gh sign-in)
# Tests that need keys never run here: run local/live.sh on a PR after you have read its diff.
#
# Agents are plug-ins: --agent <name> loads local/agents/<name>.sh (claude, codex; how to add one:
# local/agents/README.md). The agent's own sign-in is the only credential inside its container.
# --model <model> (or TP_MODEL) picks the agent's model, for the plan and the build; empty = the
# agent's default. The agent refuses a name it does not offer, and that ticket fails.
# Optional per repo: .ticket-to-pr/compose.yml, started for the agent and the gate (no keys).
set -euo pipefail

# shellcheck source=local/lib/box.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/box.sh"
# shellcheck source=local/lib/guard.sh
. "$HERE/lib/guard.sh"
# shellcheck source=local/lib/plan.sh
. "$HERE/lib/plan.sh"
# shellcheck source=local/lib/prbody.sh
. "$HERE/lib/prbody.sh"
# shellcheck source=local/lib/kit.sh
. "$HERE/lib/kit.sh"
# shellcheck source=local/lib/doctor.sh
. "$HERE/lib/doctor.sh"
# shellcheck source=local/lib/gomod.sh
. "$HERE/lib/gomod.sh"

agent_prompt() {  # agent_prompt <ticket path in /work> [gate log]
  local p="Work the ticket in $1. Follow AGENTS.md and the engineering standards it names, and the repo's own instruction files where they exist: CLAUDE.md, .github/copilot-instructions.md, and README.md for build, test and dev setup. Where they differ on code conventions, the repo's own files win; the rules in this prompt still hold. You own this codebase and will maintain it: before adding code, look for code to reuse, extend or remove, and leave what you touch simpler, not just passing. Read and follow .claude/skills/tdd/SKILL.md for each acceptance criterion, then .claude/skills/before-done/SKILL.md before you finish. Do not run git add, git commit or git push. Never edit the protected paths listed in AGENTS.md. Run ./scripts/check.sh before you finish. You have no API keys or secrets here, by design: mock external services in unit tests, and do not try to find keys. When done, write your summary to .ticket-summary.md in the repository root: at most 8 lines, no headings, and do not restate the ticket."
  if [ -n "${2:-}" ]; then
    p="$p The gate (./scripts/check.sh) failed after your first attempt. The end of its log is in .ticket-gate.log. Fix the cause, run ./scripts/check.sh until it passes, and update .ticket-summary.md."
  fi
  printf '%s' "$p"
}

# closes <ticket>: the ticket's "Closes #N" lines, so the merge closes the issue and moves the board.
closes() { grep -Eio '\b(close[sd]?|fix(e[sd])?|resolve[sd]?) #[0-9]+' "$1" | sort -u | sed '1s/^/\n/' || true; }

# outcome <ticket>: the ticket's "How we'll know it worked" section, for the PR body.
outcome() { awk '/^## /{on = ($0 ~ /^## How we.ll know it worked/); next} on' "$1" | sed '/./,$!d'; }

field() { sed -n "s/^$1:[[:space:]]*//p" "$2" | head -1 | tr -d '\r'; }

# keep_exec <work> <base>: an agent's editor can rewrite a file through a temp file and drop its
# executable bit (seen in the box: run.sh came back 0600). Put back the bit on files that had it.
keep_exec() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    chmod +x "$1/$f"; say "kept the executable bit on $f"
  done < <(git -C "$1" diff --raw --no-renames "$2" | awk -F'\t' '$1 ~ /^:100755 100644 / {print $2}')
}

# The runner's note files in a work tree. The box had the work tree: one there may be a symlink
# that would make this Mac read or write a file outside it.
NOTES=(.ticket-summary.md .ticket-gate.log .ticket.md .ticket-plan-files .ticket-plan-feedback.md)

# notes_safe <work>: after a box, each note file is a plain file or gone.
notes_safe() {
  local n
  for n in "${NOTES[@]}"; do
    if [ -L "$1/$n" ] || { [ -e "$1/$n" ] && [ ! -f "$1/$n" ]; }; then rm -rf "${1:?}/$n"; fi
  done
}

# The files the agent and the gate need, read from the commit the run works on, not the checkout.
KIT_FILES="AGENTS.md .claude/skills/tdd/SKILL.md .claude/skills/before-done/SKILL.md"

# base_missing <git dir> <rev>: one line per kit file <rev> lacks; scripts/check.sh must be executable.
base_missing() {
  local f
  [ "$(git -C "$1" ls-tree "$2" scripts/check.sh | cut -c1-6)" = 100755 ] \
    || echo "scripts/check.sh$(git -C "$1" cat-file -e "$2:scripts/check.sh" 2>/dev/null && echo ' (not executable: git update-index --chmod=+x)')"
  for f in $KIT_FILES; do git -C "$1" cat-file -e "$2:$f" 2>/dev/null || echo "$f"; done
}

# build_parts <dir> <ticket> <in_repo> <agent> <plan line> <summary> <complexity> <touched> <gate line> <gate log>:
# the parts of a built ticket's PR body (local/lib/prbody.sh).
build_parts() {
  local d="$1" ticket="$2" in_repo="$3" agent="$4" plan_line="$5" summary="$6" cx="$7" touched="$8"
  mkdir -p "$d"
  [ -z "$touched" ] || { echo "> [!WARNING]"; echo "> Changes risky paths with no reviewed plan; read the code: $(echo "$touched" | paste -sd, - | sed 's/,/, /g')"; } > "$d/lead"
  {
    if [ -n "$in_repo" ]; then echo "Ticket: \`$in_repo\` · agent: $agent"
    else echo "Ticket (not in the repo) · agent: $agent"; echo; echo '<details><summary>Ticket</summary>'; echo; cat "$ticket"; echo; echo '</details>'; fi
    [ -z "$plan_line" ] || { echo; echo "$plan_line"; }
  } > "$d/ticket"
  if [ -s "$summary" ]; then cat "$summary"; else echo "_The agent wrote no summary._"; fi > "$d/summary"
  local done_when; done_when="$(outcome "$ticket")"
  [ -z "$done_when" ] || { echo "**How we'll know it worked** (check after merge):"; echo; echo "$done_when"; } > "$d/outcome"
  [ ! -s "$cx" ] || cp "$cx" "$d/cx"
  closes "$ticket" > "$d/closes"
  {
    echo "$9"
    echo "Tests that need keys have not run: after review, \`local/live.sh <repo> <PR>\`."
    echo; echo '<details><summary>Gate log (end)</summary>'; echo; echo '```'; tail -40 "${10}"; echo '```'; echo '</details>'
  } > "$d/verify"
}

# base_branch <repo>: the branch tickets start from and open PRs against: origin's default
# branch, else (no origin) the checked-out branch.
base_branch() {
  local b=""
  if git -C "$1" remote get-url origin >/dev/null 2>&1; then
    b="$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"; b="${b:-main}"
  fi
  printf '%s' "${b:-$(git -C "$1" symbolic-ref --short HEAD)}"
}

# repo_here: the git repo of the current folder.
repo_here() {
  git rev-parse --show-toplevel 2>/dev/null || { say "error: not in a git repo: cd into the repo, or name it first"; return 1; }
}

# find_ticket <repo> <arg>: the ticket file <arg> names, as an absolute path: a file (from here or
# from the repo), or an id such as T-001 for backlog/T-001-*.md.
find_ticket() {
  local repo="$1" arg="$2" up m found=()
  if [ -f "$arg" ]; then (cd "$(dirname "$arg")" && printf '%s/%s\n' "$(pwd -P)" "$(basename "$arg")"); return; fi
  if [ -f "$repo/$arg" ]; then printf '%s/%s\n' "$repo" "$arg"; return; fi
  case "$arg" in */*|*.md|'') say "error: no ticket file $arg"; return 1 ;; esac
  up="$(printf '%s' "$arg" | tr '[:lower:]' '[:upper:]')"
  for m in "$repo/backlog/$arg.md" "$repo/backlog/$arg"-*.md "$repo/backlog/$up.md" "$repo/backlog/$up"-*.md; do
    [ -f "$m" ] || continue
    case " ${found[*]-} " in *" $m "*) ;; *) found+=("$m") ;; esac
  done
  case "${#found[@]}" in
    1) printf '%s\n' "${found[0]}" ;;
    0) say "error: no ticket $arg in $repo/backlog/ (give its id, such as T-001, or its file)"; return 1 ;;
    *) say "error: $arg matches several tickets: ${found[*]#"$repo"/}"; return 1 ;;
  esac
}

# resolve_base <repo>: "<default branch> <sha>" of the commit tickets start from (origin's default
# branch after a fetch, else the checked-out branch); on failure the reason, and status 1.
resolve_base() {
  local default sha
  if git -C "$1" remote get-url origin >/dev/null 2>&1; then
    git -C "$1" fetch -q origin
    default="$(base_branch "$1")"
    sha="$(git -C "$1" rev-parse -q --verify "origin/$default^{commit}")" || { echo "origin has no branch $default: push it first"; return 1; }
  else
    default="$(base_branch "$1")"
    sha="$(git -C "$1" rev-parse -q --verify "$default^{commit}")" || { echo "no branch $default"; return 1; }
  fi
  echo "$default $sha"
}

work_ticket() {  # work_ticket <agent> <repo> <ticket> <open_pr>; returns 2 when a plan is left waiting
  local agent="$1" repo="$2" ticket="$3" open_pr="$4"
  local agent_label="$agent${TP_MODEL:+ · model: $TP_MODEL}"
  local slug stamp run work home base branch tid title url net="bridge" proj="" status=0
  slug="$(basename "$ticket" .md | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | sed 's/-*$//')"
  stamp="$(date +%Y%m%d-%H%M%S)"
  run="$TP_HOME/runs/$stamp-$slug"; work="$run/work"; home="$run/home"
  mkdir -p "$home"; chmod 700 "$run"
  say "== $ticket ($agent) -> $run"
  local t0; t0=$(date +%s)

  # 1. fresh clone at the default branch
  local origin default rb
  origin="$(git -C "$repo" remote get-url origin 2>/dev/null || true)"
  rb="$(resolve_base "$repo")" || { say "NOT DONE $ticket: $rb"; rm -rf "$run"; return 1; }
  default="${rb% *}"; base="${rb#* }"
  git clone -q --no-hardlinks "$repo" "$work"
  [ -z "$origin" ] || git -C "$work" fetch -q "$repo" "+refs/remotes/origin/*:refs/remotes/origin/*"
  git -C "$work" checkout -q --detach "$base"
  [ -z "$origin" ] || git -C "$work" remote set-url origin "$origin"
  # Push where the checkout pushes: a repo may fetch over one URL (a read-only deploy key) and
  # push over another (git remote set-url --push origin <url>).
  local push_url; push_url="$(git -C "$repo" remote get-url --push origin 2>/dev/null || true)"
  [ -z "$push_url" ] || [ "$push_url" = "$origin" ] || git -C "$work" remote set-url --push origin "$push_url"
  # The kit: this checkout's local kit (copied into the clone), else the one committed on $base
  # (an install that is not merged yet is not there).
  local missing kit
  kit="$(kit_dir "$repo")" || true
  if [ -n "$kit" ]; then
    missing="$(kit_missing "$kit")"
    if [ -n "$missing" ]; then
      say "NOT DONE $ticket: the local kit in $kit lacks:"
      say "$(printf '%s\n' "$missing" | sed 's/^/  - /')"
      say "  Run: ticket-to-pr update"
      rm -rf "$run"; return 1
    fi
    kit_in "$kit" "$repo" "$work" "$base"; kit_out "$kit" "$work" "$base"
  else missing="$(base_missing "$work" "$base")"; fi
  if [ -z "$kit" ] && [ -n "$missing" ]; then
    say "NOT DONE $ticket: $default ($(git -C "$work" rev-parse --short "$base")) lacks the kit's files:"
    say "$(printf '%s\n' "$missing" | sed 's/^/  - /')"
    say "  Commit them and merge them into $default${origin:+ on origin}, then run the ticket again,"
    say "  or keep the kit out of the repo: bash ${HERE%/local}/get.sh --local (a local kit)."
    rm -rf "$run"; return 1
  fi
  # The risky paths as the base or the local kit has them: the agent can rewrite the clone's copy.
  [ ! -f "$work/.ticket-to-pr/plan-paths" ] || cp "$work/.ticket-to-pr/plan-paths" "$run/plan-paths"
  # The boxes' environment (service URLs, no secrets), the same way.
  [ ! -f "$work/.ticket-to-pr/env" ] || cp "$work/.ticket-to-pr/env" "$run/box.env"

  # The ticket: the committed backlog file if it is one, else a copy the change leaves out.
  local in_repo="" rel
  case "$ticket" in /*) ;; *) ticket="$PWD/$ticket" ;; esac
  rel="${ticket#"$(cd "$repo" && pwd)"/}"
  if [ "$rel" != "$ticket" ] && git -C "$work" cat-file -e "$base:$rel" 2>/dev/null; then
    in_repo="$rel"
    grep -qE '^status:[[:space:]]*ready([[:space:]]|$)' "$work/$rel" || { say "$rel is not status: ready"; rm -rf "$run"; return 1; }
  else
    cp "$ticket" "$work/.ticket.md"; rel=".ticket.md"
  fi
  tid="$(field id "$ticket" | tr -cd '[:alnum:]-')"; tid="${tid:-$(basename "$ticket" .md | tr -cd '[:alnum:]-')}"; tid="${tid:-ticket}"
  title="$(field title "$ticket")"; title="${title:-$(basename "$ticket" .md)}"
  branch="ticket/$slug-$agent-$stamp"

  # Local dependencies from the default branch's compose file (never the agent's copy).
  if [ -f "$work/.ticket-to-pr/compose.yml" ]; then
    proj="tp-$(printf '%s' "$stamp-$slug" | tr -c 'a-z0-9' '-' | cut -c1-40)"
    cp "$work/.ticket-to-pr/compose.yml" "$run/compose.yml"
    net="$(services_up "$run/compose.yml" "$proj")" || { say "NOT DONE $tid: the repo's services did not start (above). Work kept in $run"; return 1; }
  fi
  # Private Go modules from the default branch's go.mod, before any agent runs.
  local gp; gp="$(go_private)"
  gomod_load "$work" "$run" "$net" "tp-gomod-$stamp" || {
    [ -z "$proj" ] || services_down "$run/compose.yml" "$proj"; say "NOT DONE $tid: Go modules. Work kept in $run"; return 1; }

  # Agent sign-in, the only credential the agent's container gets (local/agents/<agent>.sh).
  local AGENT_ENV=() AGENT_CMD=() env_args=() gate_env=(-e LINT_BASE=HEAD) n
  agent_prepare "$home" "$run"
  for n in ${AGENT_ENV[@]+"${AGENT_ENV[@]}"}; do env_args+=(-e "$n"); done
  [ -z "$gp" ] || { env_args+=(-e "GOPRIVATE=$gp"); gate_env+=(-e "GOPRIVATE=$gp"); }
  [ ! -f "$run/box.env" ] || { env_args+=(--env-file "$run/box.env"); gate_env+=(--env-file "$run/box.env"); }

  # session <log name> <prompt>: one agent run in the box (rpi copied in when there is a plan).
  session() {
    agent_command "$2"
    [ -z "$pdir" ] || rpi_in "$work"
    [ -z "$kit" ] || kit_in "$kit" "$repo" "$work" "$base"
    box "tp-agent-$stamp" "$work" "$home" "$net" "$AGENT_TIMEOUT" ${env_args[@]+"${env_args[@]}"} -- \
      "${AGENT_CMD[@]}" > "$run/$1.log" 2>&1 || say "agent exited non-zero ($1); see $run/$1.log"
    notes_safe "$work"
    rpi_out "$work"
    [ -z "$kit" ] || kit_out "$kit" "$work" "$base"
  }
  # Hand the agent's sign-in back (a refresh inside the box would otherwise log this Mac out),
  # take it out of the box's home, and stop the services.
  end_run() { agent_finish "$home" "$run"; [ -z "$proj" ] || services_down "$run/compose.yml" "$proj"; }
  # take <name> <dest>: move an agent's note file out of the work tree.
  take() { if [ -f "$work/$1" ]; then mv "$work/$1" "$2"; else rm -f "$2"; fi; }

  # open_plan_pr: push the plan in $work/$pdir and open a draft PR for a coworker's review.
  open_plan_pr() {
    plan_out "$work" "$tid" "$pdir"
    { git -C "$work" -c core.hooksPath=/dev/null commit -q --no-verify -m "$tid: plan" &&
      git -C "$work" -c core.hooksPath=/dev/null push -q -f origin "HEAD:refs/heads/$pbranch" 2>"$run/push.log"; } \
      || { cat "$run/push.log" >&2 2>/dev/null; say "NOT DONE $tid: could not commit or push the plan. Plan kept in $work/$PLANS/$tid"; return 1; }
    ensure_plan_label "$work"
    plan_parts "$run/plan-parts" "$ticket" "$in_repo" "$tid" "$run/plan-summary.md" "$agent_label" "$risky"
    template_at "$work" "$base" > "$run/template.md"
    pr_body "$run/plan-parts" "$run/template.md" > "$run/plan-body.md"
    # A draft where the plan allows it; otherwise a normal PR (its "Plan: " title marks it).
    url="$(cd "$work" && { gh pr create --draft --base "$default" --head "$pbranch" --title "Plan: $tid: $title" --body-file "$run/plan-body.md" 2>"$run/pr.log" ||
                           gh pr create --base "$default" --head "$pbranch" --title "Plan: $tid: $title" --body-file "$run/plan-body.md" 2>>"$run/pr.log"; })" \
      || { cat "$run/pr.log" >&2; say "NOT DONE $tid: gh pr create failed (branch $pbranch is pushed)"; return 1; }
    rm -rf "$saved"   # the PR holds the plan now (gitignored here, so pulling it back is safe)
    say "PLANNED $tid: review the plan in $url, then add the $PLAN_LABEL label and run the ticket again"
    echo "$url"; return 2
  }

  # 2. the planning phase (local/lib/plan.sh). A plan that needs review waits in $saved, in your
  # checkout and not committed, for you to read and edit; --approve builds it. --plan-pr puts it in a draft PR instead,
  # for a coworker: then comments revise it and the plan-approved label builds it.
  local pdir="" reviewed=0 ppr="" purl="" approved=0 built=0 pbranch="ticket/$slug-plan" risky="" seen saved
  saved="$repo/$PLANS/$tid"
  if [ "$open_pr" = 1 ] && [ -n "$origin" ]; then
    IFS=$'\t' read -r ppr purl approved built < <(plan_pr "$work" "$pbranch") || true
  fi
  if [ -n "$ppr" ]; then
    if [ "$built" = 1 ]; then end_run; say "ALREADY BUILT $tid: $purl (merge or close it to run the ticket again)"; return 0; fi
    pdir="$(plan_dir "$tid")"; reviewed=1
    seen="$(now_utc)"   # comments made after this are read on the next run
    { git -C "$work" fetch -q origin "+refs/heads/$pbranch:refs/tp/plan" &&
      git -C "$work" checkout -q --detach refs/tp/plan &&
      base="$(git -C "$work" merge-base refs/tp/plan "origin/$default")"; } \
      || { end_run; say "NOT DONE $tid: could not fetch $pbranch"; return 1; }
    plan_in "$work" "$tid" "$pdir"
    plan_feedback "$work" "$ppr" "$(plan_seen "$work" "$ppr")" > "$work/.ticket-plan-feedback.md" \
      || { end_run; say "NOT DONE $tid: could not read the comments on $purl"; return 1; }
    if [ "$approved" = 1 ]; then
      say "plan approved on $purl: building it"
    elif [ ! -s "$work/.ticket-plan-feedback.md" ]; then
      rm -f "$work/.ticket-plan-feedback.md"; end_run
      say "PLAN WAITING $tid: $purl has no new comments and no $PLAN_LABEL label"
      return 2
    else
      session plan-revise "$(revise_prompt "$rel" "$pdir")"
      take .ticket-plan-feedback.md "$run/feedback.md"; take .ticket-plan-files "$run/plan-files"
      take .ticket-summary.md "$run/plan-summary.md"
      [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
      end_run
      plan_only "$work" "$base" "$pdir" || { say "NOT DONE $tid: plan revision refused. Work kept in $run"; return 1; }
      local revised=0
      plan_out "$work" "$tid" "$pdir"
      if ! git -C "$work" diff --cached --quiet; then
        if ! { git -C "$work" -c core.hooksPath=/dev/null commit -q --no-verify -m "$tid: plan revised" &&
               git -C "$work" -c core.hooksPath=/dev/null push -q origin "HEAD:refs/heads/$pbranch" 2>"$run/push.log"; }; then
          cat "$run/push.log" >&2 2>/dev/null; say "NOT DONE $tid: could not push the revised plan. Work kept in $run"; return 1
        fi
        revised=1
      fi
      { echo "<!-- ticket-to-pr seen=$seen -->"
        if [ "$revised" = 1 ]; then echo "Plan revised from the comments since the last version."
        else echo "Read the comments; the plan did not change."; fi
        echo; [ ! -s "$run/plan-summary.md" ] || cat "$run/plan-summary.md"; } > "$run/comment.md"
      (cd "$work" && gh pr comment "$ppr" --body-file "$run/comment.md" >/dev/null) \
        || { say "NOT DONE $tid: the plan is pushed but the comment failed; rerunning will read the same comments again"; return 1; }
      say "PLAN $([ "$revised" = 1 ] && echo REVISED || echo UNCHANGED) $tid: $purl"
      return 2
    fi
  elif plan_waiting "$repo" "$tid"; then
    pdir="$(plan_dir "$tid")"
    mkdir -p "$work/$(dirname "$pdir")"; rm -rf "${work:?}/$pdir"; cp -R "$saved" "$work/$pdir"
    if [ "$PLAN_APPROVE" = 1 ]; then
      [ ! -s "$saved/feedback.md" ] || cp "$saved/feedback.md" "$work/.ticket-plan-feedback.md"
      risky="$(plan_protected "$saved/plan-files")"
      if [ -n "$risky" ]; then end_run; say "$(plan_protected_stop "$tid" "$risky" "$saved")"; return 1; fi
      reviewed=1; say "building the plan you approved in $saved"
    elif [ "$PLAN_TO_PR" = 1 ]; then
      end_run
      [ ! -f "$saved/summary.md" ] || cp "$saved/summary.md" "$run/plan-summary.md"
      open_plan_pr; return
    elif [ -s "$saved/feedback.md" ]; then
      cp "$saved/feedback.md" "$work/.ticket-plan-feedback.md"
      session plan-revise "$(revise_prompt "$rel" "$pdir")"
      rm -f "$work/.ticket-plan-feedback.md"; take .ticket-plan-files "$run/plan-files"; take .ticket-summary.md "$run/plan-summary.md"
      [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
      end_run
      plan_only "$work" "$base" "$pdir" || { say "NOT DONE $tid: plan revision refused. Work kept in $run"; return 1; }
      save_plan "$work" "$pdir" "$run" "$saved"
      mv "$saved/feedback.md" "$saved/feedback-$stamp.md"
      say "PLAN REVISED $tid from your feedback.md"; plan_next "$saved" "$repo" "$ticket" "$tid"
      return 2
    else
      end_run; say "PLAN WAITING $tid: no feedback.md yet"; plan_next "$saved" "$repo" "$ticket" "$tid"
      return 2
    fi
  elif [ "$PLAN_APPROVE" = 1 ]; then
    end_run; say "NOT DONE $tid: --approve, but no plan is waiting in $saved"; return 1
  elif [ "$(plan_mode "$ticket")" != skip ]; then
    pdir="$(plan_dir "$tid")"
    session plan "$(plan_prompt "$rel" "$pdir")"
    take .ticket-plan-files "$run/plan-files"; take .ticket-summary.md "$run/plan-summary.md"
    [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
    if ! plan_only "$work" "$base" "$pdir"; then end_run; say "NOT DONE $tid: planning failed. Work kept in $run"; return 1; fi
    [ "$rel" != .ticket.md ] || mv "$run/.ticket.tmp" "$work/.ticket.md"
    risky="$(plan_protected "$run/plan-files")"
    if [ -n "$risky" ]; then   # the agent may never change these: do not build, a person does
      end_run; save_plan "$work" "$pdir" "$run" "$saved"
      say "$(plan_protected_stop "$tid" "$risky" "$saved")"; return 1
    fi
    if [ -s "$run/plan-paths" ]; then
      # The file list is the agent's own word; with no list, assume the worst.
      if [ -s "$run/plan-files" ]; then risky="$(risky_files "$run/plan-paths" < "$run/plan-files")"
      else risky="the plan lists no files (.ticket-plan-files missing)"; fi
    fi
    [ "$(plan_mode "$ticket")" != review ] || risky="${risky:-every plan waits for your review unless the ticket says plan: auto}"
    if [ "$PLAN_TO_PR" = 1 ]; then
      end_run
      open_plan_pr; return
    elif [ -n "$risky" ]; then
      end_run
      save_plan "$work" "$pdir" "$run" "$saved"
      say "PLAN READY $tid: it needs your review ($(echo "$risky" | paste -sd, - | sed 's/,/, /g'))"
      plan_next "$saved" "$repo" "$ticket" "$tid"
      return 2
    fi
    say "plan touches no risky path: building it without a review"
  fi

  # 3-5. the build, guard and gate, with one retry
  local attempt gate_ok=0 why="" tree=""
  for attempt in 1 2; do
    local log_tail="" prompt
    [ "$attempt" = 1 ] || { tail -150 "$run/gate.log" > "$work/.ticket-gate.log"; log_tail=1; }
    prompt="$(agent_prompt "$rel" "$log_tail")"
    [ -z "$pdir" ] || prompt="$prompt$(build_with_plan "$pdir")"
    session "agent-$attempt" "$prompt"
    rm -f "$work/.ticket-gate.log" "$work/.ticket-plan-files"
    [ -f "$work/.ticket-summary.md" ] && cp "$work/.ticket-summary.md" "$run/summary.md"
    mv "$work/.ticket-summary.md" "$run/.summary.tmp" 2>/dev/null || true
    mv "$work/.ticket-plan-feedback.md" "$run/.feedback.tmp" 2>/dev/null || true
    [ "$rel" != .ticket.md ] || mv "$work/.ticket.md" "$run/.ticket.tmp"
    keep_exec "$work" "$base"
    if ! guard "$work" "$base" "$pdir"; then why="guard"; break; fi
    tree="$(git -C "$work" write-tree)"   # the guarded change: exactly this is committed
    git -C "$work" reset -q
    [ -z "$kit" ] || kit_in "$kit" "$repo" "$work" "$base"   # the kit's gate, fresh: not the agent's copy
    mkdir -p "$run/gate-home"
    if box "tp-gate-$stamp" "$work" "$run/gate-home" "$net" "$GATE_TIMEOUT" "${gate_env[@]}" -- \
         ./scripts/check.sh > "$run/gate.log" 2>&1; then
      gate_ok=1; break
    fi
    notes_safe "$work"   # the gate ran the agent's code
    why="gate"; say "gate failed (attempt $attempt); log $run/gate.log"
    [ "$rel" != .ticket.md ] || mv "$run/.ticket.tmp" "$work/.ticket.md"
    mv "$run/.summary.tmp" "$work/.ticket-summary.md" 2>/dev/null || true
    mv "$run/.feedback.tmp" "$work/.ticket-plan-feedback.md" 2>/dev/null || true
  done
  end_run

  local mins=$(( ($(date +%s) - t0 + 59) / 60 ))
  if [ "$gate_ok" != 1 ]; then
    say "NOT DONE $tid after ${mins} min: $why failed. Work kept in $run"
    return 1
  fi

  # 6. commit, push, PR: runs no code from the change (hooks off, host git config only).
  # Commit the tree the guard passed, not whatever the gate left behind (lockfiles, caches).
  git -C "$work" read-tree "$tree"
  [ -z "$pdir" ] || plan_keep "$work" "$tid" "$pdir"
  if [ -n "$in_repo" ]; then
    git -C "$work" show "$base:$in_repo" | sed -E 's/^status:[[:space:]]*ready/status: in-review/' > "$run/ticket.md"
    git -C "$work" update-index --add --cacheinfo "100644,$(git -C "$work" hash-object -w "$run/ticket.md"),$in_repo"
  fi
  git -C "$work" -c core.hooksPath=/dev/null commit -q --no-verify -m "$tid: $title"
  git -C "$work" checkout -q -- . 2>/dev/null || true
  # Complexity of the changed files before and after (local/lib/complexity.py), in a box: no keys.
  mkdir -p "$run/cx-home"; cp "$HERE/lib/complexity.py" "$run/cx-home/"
  box "tp-cx-$stamp" "$work" "$run/cx-home" bridge 600 -- python3 /home/agent/complexity.py "$base" \
    > "$run/complexity.md" 2>"$run/complexity.log" || true
  # Risky paths changed without a reviewed plan: say so first, so the reviewer reads the code.
  local touched=""
  if [ "$reviewed" != 1 ] && [ -s "$run/plan-paths" ]; then
    touched="$(git -C "$work" diff --name-only "$base" HEAD | risky_files "$run/plan-paths")"
  fi
  local plan_line=""
  [ -z "$pdir" ] || plan_line="$(plan_note "$ppr" "$reviewed")"
  build_parts "$run/body" "$ticket" "$in_repo" "$agent_label" "$plan_line" "$run/summary.md" "$run/complexity.md" "$touched" \
    "Gate \`scripts/check.sh\` passed locally before this PR opened (attempt $attempt, ${mins} min, no secrets)." "$run/gate.log"
  template_at "$work" "$base" > "$run/template.md"   # from the base, never the change
  pr_body "$run/body" "$run/template.md" > "$run/body.md"
  if [ "$open_pr" != 1 ]; then
    [ -z "$pdir" ] || plan_built "$work" "$pdir" "$saved" "commit in $work (--no-pr)"
    say "DONE $tid in ${mins} min (no PR: --no-pr). Commit in $work, body $run/body.md"
    return 0
  fi
  if [ -n "$ppr" ]; then   # the plan's draft PR gets the code and becomes ready for review
    git -C "$work" -c core.hooksPath=/dev/null push -q origin "HEAD:refs/heads/$pbranch" 2>"$run/push.log" \
      || { cat "$run/push.log" >&2; say "NOT DONE $tid: push failed. Commit kept in $work"; return 1; }
    (cd "$work" && gh pr edit "$ppr" --title "$tid: $title" --body-file "$run/body.md" >/dev/null && gh pr ready "$ppr" >/dev/null) \
      || { say "NOT DONE $tid: the code is pushed to $purl but the PR could not be updated"; return 1; }
    plan_built "$work" "$pdir" "$saved" "$purl"
    say "DONE $tid in ${mins} min: $purl"
    echo "$purl"
    return 0
  fi
  git -C "$work" -c core.hooksPath=/dev/null push -q origin "HEAD:refs/heads/$branch" 2>"$run/push.log" \
    || { cat "$run/push.log" >&2; say "NOT DONE $tid: push failed. Commit kept in $work"; return 1; }
  url="$(cd "$work" && gh pr create --base "$default" --head "$branch" --title "$tid: $title" --body-file "$run/body.md" 2>"$run/pr.log")" \
    || { cat "$run/pr.log" >&2; say "NOT DONE $tid: gh pr create failed (branch $branch is pushed)"; return 1; }
  [ -z "$pdir" ] || plan_built "$work" "$pdir" "$saved" "$url"
  say "DONE $tid in ${mins} min: $url"
  echo "$url"
}

# services_hint <gate log> <work>: when a failed gate's log reads like tests that could not reach a
# service (a database, cache or broker), what to do about it; nothing otherwise.
services_hint() {
  local hit
  hit="$(grep -m1 -iE 'connection refused|dial tcp|no such host|i/o timeout|could not translate host name|name or service not known|ECONNREFUSED|docker: (no such file or directory|not found|command not found)' "$1" 2>/dev/null)" || return 0
  say "The log reads like the gate needed a service the box does not have: $(printf '%s' "$hit" | cut -c1-160)"
  case "$hit" in *docker:*) say "  The box has no docker: a make target that starts containers cannot run there; leave it out of MAKE_TARGETS." ;; esac
  if [ -f "$2/.ticket-to-pr/compose.yml" ]; then
    say "  .ticket-to-pr/compose.yml is there: the box reaches each service by its name (db:5432), not localhost."
  else
    say "  The box has none: list the services the tests need in .ticket-to-pr/compose.yml (no secrets; INSTALL.md, \"needs a database or broker\"), then ticket-to-pr --gate-only."
  fi
}

# gate_run <work> <run> <stamp>: scripts/check.sh in the box on <work>, with the repo's services and
# private Go modules; the log is <run>/gate.log. Returns the gate's status.
gate_run() {
  local work="$1" run="$2" stamp="$3" net="bridge" proj="" status=0
  if [ -f "$work/.ticket-to-pr/compose.yml" ]; then
    proj="tp-gate-$stamp"
    net="$(services_up "$work/.ticket-to-pr/compose.yml" "$proj")" || {
      echo "the repo's services (.ticket-to-pr/compose.yml) did not start: the gate did not run" > "$run/gate.log"; return 1; }
  fi
  local gp gate_env=(-e LINT_BASE=HEAD); gp="$(go_private)"
  [ -z "$gp" ] || gate_env+=(-e "GOPRIVATE=$gp")
  [ ! -f "$work/.ticket-to-pr/env" ] || gate_env+=(--env-file "$work/.ticket-to-pr/env")
  if gomod_load "$work" "$run" "$net" "tp-gomod-$stamp"; then
    box "tp-gate-$stamp" "$work" "$run/home" "$net" "$GATE_TIMEOUT" "${gate_env[@]}" -- \
      ./scripts/check.sh > "$run/gate.log" 2>&1 || status=$?
  else status=1; echo "Go modules could not be loaded; see $run/gomod.log" > "$run/gate.log"; fi
  [ -z "$proj" ] || services_down "$work/.ticket-to-pr/compose.yml" "$proj"
  return "$status"
}

# Run the gate on a repo's working tree exactly as a ticket's gate runs: in a box with no keys,
# with the services from .ticket-to-pr/compose.yml. Used when installing the kit.
gate_only() {  # gate_only <repo>
  local repo="$1" stamp run status=0
  stamp="$(date +%Y%m%d-%H%M%S)"; run="$TP_HOME/runs/$stamp-gate-only"
  mkdir -p "$run/home"
  rsync -a --exclude .venv --exclude node_modules "$repo/" "$run/work/"
  # A git worktree's .git is a file naming a folder the box cannot see: give the copy its own.
  if [ -f "$repo/.git" ]; then
    rm -f "$run/work/.git"
    git clone -q --no-checkout "$repo" "$run/gitcopy" && mv "$run/gitcopy/.git" "$run/work/.git" && rm -rf "$run/gitcopy"
    git -C "$run/work" reset -q   # index = HEAD; the working tree stays as it is
  fi
  local kit; kit="$(kit_dir "$repo")" || true
  [ -z "$kit" ] || kit_copy "$kit" "$run/work"
  gate_run "$run/work" "$run" "$stamp" || status=$?
  tail -25 "$run/gate.log" >&2
  if [ "$status" = 0 ]; then say "GATE PASSED in the box (log $run/gate.log)"; rm -rf "$run/work"
  else say "GATE FAILED in the box (exit $status). Log and copy kept in $run"; services_hint "$run/gate.log" "$run/work"; fi
  return "$status"
}

# base_gate <repo>: the gate on the commit tickets start from, before any agent. A pass is kept in
# $TP_HOME/base-gate for that commit, image and gate file, so the next run skips it.
base_gate() {
  local repo="$1" rb sha kit work run stamp mark id gh status=0
  rb="$(resolve_base "$repo")" || return 0   # work_ticket says why
  sha="${rb#* }"
  kit="$(kit_dir "$repo")" || true
  stamp="$(date +%Y%m%d-%H%M%S)"; mkdir -p "$TP_HOME/runs"
  run="$(mktemp -d "$TP_HOME/runs/$stamp-base-gate.XXXXXX")"; work="$run/work"
  mkdir -p "$run/home"
  git clone -q --no-hardlinks "$repo" "$work"
  git -C "$work" fetch -q "$repo" "+refs/remotes/origin/*:refs/remotes/origin/*" 2>/dev/null || true
  git -C "$work" checkout -q --detach "$sha"
  if [ -n "$kit" ]; then
    [ -z "$(kit_missing "$kit")" ] || { rm -rf "$run"; return 0; }
    kit_in "$kit" "$repo" "$work" "$sha"   # the gate a ticket gets: kit_in again before its gate, no kit_out
  else
    [ -z "$(base_missing "$work" "$sha")" ] || { rm -rf "$run"; return 0; }
  fi
  id="$(docker image inspect -f '{{.Id}}' "$IMAGE")"; gh="$(shasum -a 256 "$work/scripts/check.sh" | cut -c1-12)"
  mark="$TP_HOME/base-gate/$(printf '%s-%s-%s' "$sha" "$id" "$gh" | tr -c 'A-Za-z0-9._-' '_')"
  if [ -f "$mark" ]; then say "base gate: passed on ${sha:0:9} before, skipped"; rm -rf "$run"; return 0; fi
  say "base gate: running the gate on ${sha:0:9} before any ticket"
  gate_run "$work" "$run" "$stamp" || status=$?
  if [ "$status" = 0 ]; then
    mkdir -p "$TP_HOME/base-gate"; touch "$mark"; rm -rf "$run"; return 0
  fi
  say "BASE GATE FAILED: the gate fails on ${sha:0:9} without any ticket (the base or the box, not a ticket's work). No agent was run. Log: $run/gate.log"
  services_hint "$run/gate.log" "$work"
  return 1
}

# The subcommands: sub_<name> <repo or empty> <agent> <check 0|1>.
sub_doctor() { doctor "$1" "$2"; }
sub_uninstall() {
  [ -n "$1" ] || die "not in a git repo: cd into the repo to uninstall from, or name it"
  local c=(); [ "$3" = 0 ] || c=(--check)
  exec "${HERE%/local}/install.sh" --uninstall ${c[@]+"${c[@]}"} "$1"
}
# sub_prune: remove the run folders (clone and logs) not touched for $PRUNE_DAYS days.
sub_prune() {
  local old r
  old="$(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 -mmin "+$(( PRUNE_DAYS * 1440 ))" 2>/dev/null | sort || true)"
  [ -n "$old" ] || { say "nothing to remove: no run folder is older than $PRUNE_DAYS days"; return 0; }
  while IFS= read -r r; do
    if [ "$3" = 1 ]; then say "would remove $r"
    else chmod -R u+w "$r" 2>/dev/null; rm -rf "$r"; say "removed $r"; fi
  done <<< "$old"
}
sub_update() {
  local kit="${HERE%/local}" behind
  if ! git -C "$kit" rev-parse --git-dir >/dev/null 2>&1; then say "kit in $kit is not a git checkout: not updated"
  elif [ -n "$(git -C "$kit" status --porcelain)" ]; then say "kit in $kit has local changes: not updated"
  elif ! git -C "$kit" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then say "kit in $kit follows no GitHub branch: not updated"
  elif ! git -C "$kit" fetch -q; then say "could not reach GitHub: kit not updated"
  else
    behind="$(git -C "$kit" rev-list --count 'HEAD..@{u}' 2>/dev/null || echo 0)"
    if [ "$behind" = 0 ]; then say "kit is current ($(git -C "$kit" rev-parse --short HEAD))"
    elif [ "$3" = 1 ]; then say "kit is $behind commit(s) behind: ticket-to-pr update takes them"
    else git -C "$kit" merge -q --ff-only '@{u}' && say "kit updated to $(git -C "$kit" rev-parse --short HEAD)"; fi
  fi
  if [ -z "$1" ]; then say "not in a git repo: only the kit was checked"; return 0; fi
  local c=(); [ "$3" = 0 ] || c=(--check)
  exec "$kit/install.sh" --update ${c[@]+"${c[@]}"} "$1"
}

# load_agent <name>: source local/agents/<name>.sh and check it defines the contract.
load_agent() {
  local f="$HERE/agents/$1.sh" fn
  case "$1" in ''|*[!a-z0-9-]*) die "--agent takes a name such as claude or codex" ;; esac
  [ -f "$f" ] || die "no agent '$1': known are $(find "$HERE/agents" -name '*.sh' -exec basename {} .sh \; | sort | tr '\n' ' ')(add one: local/agents/README.md)"
  # shellcheck source=/dev/null
  . "$f"
  for fn in agent_check agent_prepare agent_command agent_finish; do
    declare -F "$fn" >/dev/null || die "$f does not define $fn (see local/agents/README.md)"
  done
}

main() {
  local agent="${TP_AGENT:-claude}" open_pr=1 rebuild=0 gate=0 sub="" check=0
  PLAN_APPROVE=0; PLAN_TO_PR=0; PRUNE_DAYS=""
  case "${1:-}" in update|uninstall|doctor|prune|login) sub="$1"; shift ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) check=1; shift ;;
      --days) [ $# -ge 2 ] || die "--days takes a number"; PRUNE_DAYS="$2"; shift 2 ;;
      --agent) [ $# -ge 2 ] || die "--agent takes a name"; agent="$2"; shift 2 ;;
      --model) [ $# -ge 2 ] || die "--model takes a model name"; TP_MODEL="$2"; shift 2 ;;
      --no-pr) open_pr=0; shift ;;
      --rebuild) rebuild=1; shift ;;
      --approve) PLAN_APPROVE=1; shift ;;
      --plan-pr) PLAN_TO_PR=1; shift ;;
      --gate-only) gate=1; shift ;;
      -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0"; exit 0 ;;
      -*) die "unknown option $1" ;;
      *) break ;;
    esac
  done
  [ "$check" = 0 ] || [ "$sub" = update ] || [ "$sub" = uninstall ] || [ "$sub" = prune ] || die "--check goes with update, uninstall or prune"
  [ -z "$PRUNE_DAYS" ] || [ "$sub" = prune ] || die "--days goes with prune"
  if [ "$sub" = prune ]; then
    case "$PRUNE_DAYS" in ''|*[!0-9]*|0*) die "usage: ticket-to-pr prune --days N [--check]   (N a whole number of days, 1 or more)" ;; esac
    [ $# = 0 ] || die "usage: ticket-to-pr prune --days N [--check]"
    sub_prune "" "$agent" "$check"; return
  fi
  if [ "$sub" = login ]; then
    load_agent "$agent"
    declare -F agent_login >/dev/null || die "agent $agent signs in with its own tool: see local/agents/$agent.sh"
    agent_login "$@"; return
  fi
  local repo
  if [ -n "$sub" ]; then
    if [ $# -ge 1 ] && [ -d "$1" ]; then repo="$(cd "$1" && pwd -P)"; shift; else repo="$(repo_here 2>/dev/null)" || repo=""; fi
    [ $# = 0 ] || die "usage: ticket-to-pr $sub$([ "$sub" = doctor ] || echo ' [--check]') [<repo-dir>]"
    sub_"$sub" "$repo" "$agent" "$check"; return
  fi
  # The repo: named first, or the one this folder is in.
  if [ $# -ge 1 ] && [ -d "$1" ]; then repo="$(cd "$1" && pwd -P)"; shift
  else repo="$(repo_here)" || exit 1; fi
  if [ "$gate" = 1 ]; then
    [ $# = 0 ] || die "usage: ticket-to-pr --gate-only [<repo-dir>]"
    [ -x "$repo/scripts/check.sh" ] || [ -n "$(kit_dir "$repo")" ] || die "no kit in $repo: bash ${HERE%/local}/get.sh --local"
    need_docker; repo_memory "$repo"; repo_cache "$repo"; ensure_image "$rebuild"; gate_only "$repo"; return
  fi
  [ $# -ge 1 ] || die "usage: ticket-to-pr [--agent <name>] [--model <model>] [--no-pr] [--approve|--plan-pr] [<repo-dir>] <ticket id or file>... | ticket-to-pr --gate-only [<repo-dir>]"
  [ "$PLAN_APPROVE$PLAN_TO_PR" != 11 ] || die "--approve builds a plan, --plan-pr sends it for review: pick one"
  [ "$PLAN_TO_PR$open_pr" != 10 ] || die "--plan-pr opens a PR: drop --no-pr"
  load_agent "$agent"
  TP_MODEL="${TP_MODEL:-}"
  case "$TP_MODEL" in *[!A-Za-z0-9._:/-]*) die "--model takes a model name such as sonnet or gpt-5.6-luna" ;; esac
  export TP_MODEL
  [ -x "$repo/scripts/check.sh" ] || [ -n "$(kit_dir "$repo")" ] || die "no kit in $repo: bash ${HERE%/local}/get.sh --local"
  local tickets=() t
  for t in "$@"; do t="$(find_ticket "$repo" "$t")" || exit 1; tickets+=("$t"); done
  set -- "${tickets[@]}"
  agent_check
  need_docker; repo_memory "$repo"; repo_cache "$repo"; ensure_image "$rebuild"
  base_gate "$repo" || exit 1
  local failed=0 waiting=0 rc
  for t in "$@"; do
    rc=0; work_ticket "$agent" "$repo" "$t" "$open_pr" || rc=$?
    case "$rc" in 0) ;; 2) waiting=$((waiting + 1)) ;; *) failed=$((failed + 1)) ;; esac
  done
  local plans=""
  [ "$waiting" = 0 ] || plans=", $waiting plan$([ "$waiting" = 1 ] || echo s) waiting"
  say "$(( $# - failed - waiting )) of $# tickets done$plans"
  [ "$failed" = 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
