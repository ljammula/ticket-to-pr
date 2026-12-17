#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV, AGENT_CMD and AGENT_HOSTS are read by run.sh, which sources this file
# Any agent the kit does not drive itself: an IDE agent, a person, or another harness. The box
# waits; you (or it) work the ticket in the run's work folder on this Mac, then create
# .ticket-done there. Everything after is the same: guard, gate, one retry (it waits again, with
# the gate log in .ticket-gate.log), red on base, PR. The work is NOT confined to the box: whatever
# edits the folder runs with your rights, so use this for agents you would let edit your checkout.
#   TP_EXTERNAL_WAIT  seconds to wait for .ticket-done (default: the agent timeout)
# The contract every agent file meets is in local/agents/README.md.

agent_check() { :; }

# agent_secrets: nothing of the kit's reaches the box. If your agent's sign-in could end up in the
# work folder, name its env vars in TP_EXTERNAL_SECRETS (space-separated) and run.sh checks the
# commit and the PR for their values.
agent_secrets() {
  local n
  for n in ${TP_EXTERNAL_SECRETS:-}; do
    case "$n" in ''|[0-9]*|*[!A-Za-z0-9_]*) continue ;; esac
    [ -z "${!n:-}" ] || printf '%s\n' "${!n}"
  done
  return 0
}

agent_prepare() {  # agent_prepare <home> <run>
  AGENT_ENV=(); AGENT_HOSTS=(); AGENT_OUTSIDE=1   # the PR says the lock held for the gates only
  say "external agent: the work folder is $2/work; the prompt is in $2/work/.ticket-prompt.md"
}

agent_command() {  # agent_command <prompt>
  local wait="${TP_EXTERNAL_WAIT:-${AGENT_TIMEOUT:-3600}}"
  # The box writes the prompt where the outside agent can read it, then waits for the marker.
  # shellcheck disable=SC2016  # the script runs in the box, which expands it
  AGENT_CMD=(bash -c 'printf "%s\n" "$1" > /work/.ticket-prompt.md; rm -f /work/.ticket-done
    echo "waiting for /work/.ticket-done"; n=0
    while [ ! -f /work/.ticket-done ] && [ "$n" -lt "$2" ]; do sleep 2; n=$((n + 2)); done
    rm -f /work/.ticket-prompt.md; [ -f /work/.ticket-done ] && rm -f /work/.ticket-done && echo done' _ "$1" "$wait")
}

agent_finish() { :; }  # agent_finish <home> <run>
