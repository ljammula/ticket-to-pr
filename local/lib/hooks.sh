#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154  # shares work_ticket's variables (run.sh)
# What an agent's own hooks run in its box, each from the run's hook folder, mounted read-only at /tp-hook:
# - before a step: local/hook/refuse.py stops a change to a protected path and a few harmful commands, and tells the
#   agent what to do instead. Always on, in every session that works on the ticket. Its paths are the guard's own
#   (PROTECTED, GIT_META, AGENTS_HOME), and the guard still decides: a script can change a file past any hook.
# - after a step: the edit check (local/lib/editcheck.sh), where TP_EDIT_CHECK is on.
# An agent takes part with agent_hook in its file (local/agents/README.md). Sourced by run.sh.

HOOK_ARGS=()       # the docker args of a session with hooks
HOOK_BOX=()        # those an agent's own wiring adds (agent_hook)

# hook_session <session name>: REFUSE_HOOK and EDIT_HOOK (for agent_hook and agent_command) and HOOK_ARGS for this session.
hook_session() {
  local d="$run/hook"
  REFUSE_HOOK="" HOOK_ARGS=() HOOK_BOX=()
  edit_session "$1"
  declare -F agent_hook >/dev/null || return 0
  mkdir -p "$d"
  cp "$HERE"/hook/refuse.* "$d/"
  refuse_rules > "$d/refuse.json"
  REFUSE_HOOK=/tp-hook
  if ! agent_hook "$d" "$home"; then
    say "warning: this session goes without hooks: the guard and the gate check its work as ever"
    REFUSE_HOOK="" EDIT_HOOK="" HOOK_BOX=(); return 0
  fi
  HOOK_ARGS=(-v "$d:/tp-hook:ro" ${HOOK_BOX[@]+"${HOOK_BOX[@]}"})
}
# refuse_rules: what refuse.py holds a step against. ticket.yml's agent job writes the same from the guard.sh it fetched.
refuse_rules() {
  jq -n --arg p "$PROTECTED|$GIT_META" --arg a "$AGENTS_HOME" --arg plan "${pdir:-}" --arg b "$base" '{protected: $p, agents_home: $a, plan: $plan, base: $b}'
}

# refused_row: result.tsv's row, how many steps were refused, as the box reports it: it informs and decides nothing.
refused_row() {
  local n=0 f="${home:-}/.tp-refused"
  ! box_path_ok "${home:-}" .tp-refused || [ ! -f "$f" ] || n="$(head -c 1000000 "$f" | LC_ALL=C grep -acxE 'command|protected')" || true
  printf 'steps_refused\t%s\n' "${n:-0}"
}
