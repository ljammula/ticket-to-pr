#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # shares work_ticket's variables (run.sh)
# The edit check (TP_EDIT_CHECK=on|off, off by default): after each edit or command of the building
# agent, the repo's own scripts/check-repo.sh runs in the box, and the agent gets each problem that is
# new since the base, once, in the script's words. It only tells: the gate decides, as without it.
# Build, retry, --revise and fix sessions; never a plan, reproduce first, a review or --learn.
#
# What runs is local/hook/edit_check.py on a copy of the working files, with scripts/ as the base
# commit (or the local kit) has it: both are mounted read-only at /tp-hook, outside the agent's reach.
# An agent takes part with agent_hook and EDIT_HOOK in its file (local/agents/README.md). Sourced by run.sh.

EDIT_CHECK="${TP_EDIT_CHECK:-off}"
EDIT_DIR=""        # the run's hook folder, when this ticket's sessions get the hook
EDIT_BOX=()        # the docker args a session with the hook gets
HOOK_BOX=()        # those an agent's own wiring adds (agent_hook)
EDIT_ROWS="$(printf '^[a-z0-9-]{1,40}\t(ran|stopped|could not run)\t[0-9]{1,9}\t[0-9]{1,6}$')"

edit_setting() { case "$EDIT_CHECK" in on|off) ;; *) die "TP_EDIT_CHECK must be on or off, not '$EDIT_CHECK'" ;; esac; }

# edit_ready: before a ticket's first session, its hook folder (<run>/hook) from $base, never from the
# work tree. Leaves EDIT_DIR empty, and says why, where there is nothing to run or no way to run it.
edit_ready() {
  EDIT_DIR="" HOOK_BOX=()
  [ "$EDIT_CHECK" = on ] || return 0
  local d="$run/hook"
  declare -F agent_hook >/dev/null || { say "edit check: on, but not for the $agent agent: it has no hook"; return 0; }
  rm -rf "$d"; mkdir -p "$d"
  edit_scripts "$d" || { say "edit check: on, but the scripts/ of the base commit could not be read: this ticket goes without"; return 0; }
  if [ -L "$d/scripts" ] || [ -L "$d/scripts/check-repo.sh" ] || [ ! -f "$d/scripts/check-repo.sh" ] || [ ! -x "$d/scripts/check-repo.sh" ]; then
    say "edit check: on, but this repo has no scripts/check-repo.sh to run (INSTALL.md, The repo's own checks)"; return 0
  fi
  cp "$HERE/hook/edit_check.py" "$HERE/hook/pi.ts" "$HERE/hook/opencode.js" "$d/"
  agent_hook "$d" "$home"
  EDIT_DIR="$d"
}
# edit_scripts <dir>: scripts/ as the gate will have it: the base commit's, then the local kit's over it.
edit_scripts() {
  ( export GIT_INDEX_FILE="$1/index"
    git -C "$work" read-tree "$base" && git -C "$work" ls-files -z -- scripts | git -C "$work" checkout-index -z --stdin --prefix="$1/" ) || return 1
  rm -f "$1/index"
  [ -n "$kit" ] || return 0
  local rel   # file by file, each through clear_path: the base may hold a link where the kit has a file
  while IFS= read -r rel; do
    case "$rel" in scripts/*) clear_path "$1" "$rel"; cp -p "$kit/$rel" "$1/$rel" ;; esac
  done < <(kit_list "$kit")
}

# edit_session <session name>: EDIT_HOOK (for agent_command) and EDIT_BOX for this session: set for one
# that builds, empty for any other.
edit_session() {
  EDIT_HOOK="" EDIT_BOX=()
  [ -n "$EDIT_DIR" ] || return 0
  case "$1" in agent-*|review-fix-*) ;; *) return 0 ;; esac
  # "kit": a local kit's files, which kit_in puts in the work folder for the session only.
  { [ -z "$kit" ] || kit_list "$kit"; } | jq -cRn --arg s "$1" --arg b "$base" '{session: $s, base: $b, kit: [inputs]}' > "$EDIT_DIR/session.json"
  EDIT_HOOK=/tp-hook
  EDIT_BOX=(-v "$EDIT_DIR:/tp-hook:ro" ${HOOK_BOX[@]+"${HOOK_BOX[@]}"})
}

# edit_take <home>: after a session, the hook's own record into <run>/edit-check.tsv: lines of the
# expected form only. The box wrote it, so it informs and decides nothing.
edit_take() {
  [ -n "$EDIT_DIR" ] && box_path_ok "$1" .tp-edit-check/runs.tsv && [ -f "$1/.tp-edit-check/runs.tsv" ] && [ ! -L "$1/.tp-edit-check/runs.tsv" ] || return 0
  { head -c 1000000 "$1/.tp-edit-check/runs.tsv" | LC_ALL=C grep -aE "$EDIT_ROWS" || true; } > "$run/edit-check.tsv"
}
# edit_sums: "<times it ran to its end> <times it did not> <seconds> <problems told>".
edit_sums() {
  { [ ! -f "$run/edit-check.tsv" ] || cat "$run/edit-check.tsv"; } \
    | awk -F'\t' '{ if ($2 == "ran") ran++; else cut++; ms += $3; told += $4 } END { printf "%d %d %d %d\n", ran, cut, (ms + 500) / 1000, told }'
}
# edit_rows: result.tsv's rows.
edit_rows() {
  local ran cut secs told how=on
  [ -n "$EDIT_DIR" ] || how="on, nothing to run"
  [ "$EDIT_CHECK" = on ] || how=off
  printf 'edit_check\t%s\n' "$how"
  [ -n "$EDIT_DIR" ] || return 0
  read -r ran cut secs told < <(edit_sums)
  printf 'edit_checks_run\t%s\nedit_checks_cut\t%s\nedit_check_seconds\t%s\nedit_check_told\t%s\n' "$ran" "$cut" "$secs" "$told"
}
# edit_warn: the PR's warning when it was on and never ran. edit_details: the PR's line otherwise.
edit_warn() {
  local ran; read -r ran _ < <(edit_sums)
  [ -z "$EDIT_DIR" ] || [ "$ran" != 0 ] || echo "The edit check (TP_EDIT_CHECK) was on and never ran to its end: the agent heard of this repo's own rules only from the gate."
}
edit_details() {
  local ran cut secs told; read -r ran cut secs told < <(edit_sums)
  [ -z "$EDIT_DIR" ] || [ "$ran" = 0 ] || { echo; echo "Edit check: ran $ran time(s) in $secs s and told the agent of $told new problem(s)$([ "$cut" = 0 ] || echo "; $cut more stopped or could not run"), as the box reports it."; }
}
