#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_HOSTS are read by run.sh, which sources this file
# The login relay: the agent's sign-in stays out of its box. The box gets a placeholder and the
# address of a small container (local/egress/relay.py) that puts the real credential on the calls to
# the model API; the box can no longer reach that API any other way. Sourced by run.sh, never run.
#
#   TP_LOGIN_RELAY=on (default) | off    off: the sign-in goes in the box, as before the relay
#
# An agent takes part by setting, in its agent_prepare (local/agents/README.md):
#   AGENT_RELAY=(<host> <variable of its sign-in> <variable of its API address> "<METHOD> <path>"... ["<Header>: <variable>"...])
# The API address variable may be "" for an agent told $RELAY_ADDR another way. A header is one the relay sets
# itself, such as the account the sign-in is for: its value stays out of the box, and the box's own is dropped.
# It needs the network lock: with TP_EGRESS=off the sign-in goes in the box.

AGENT_RELAY=() RELAY_ENV=() RELAY_ADDR=http://tp-relay:3129
relay_on() { [ "$EGRESS" = on ] && [ "${TP_LOGIN_RELAY:-on}" != off ] && [ "${#AGENT_RELAY[@]}" -gt 3 ]; }

# relay_take: after agent_prepare, take the sign-in out of what the box gets (AGENT_ENV), and the
# model API and its sign-in's hosts off what it may reach (AGENT_HOSTS). Nothing without a relay.
relay_take() {
  relay_on || return 0
  local n pass_on=()
  for n in ${AGENT_ENV[@]+"${AGENT_ENV[@]}"}; do [ "${n%%=*}" = "${AGENT_RELAY[1]}" ] || pass_on+=("$n"); done
  AGENT_ENV=(${pass_on[@]+"${pass_on[@]}"}); AGENT_HOSTS=()
}

# relay_up <run> <stamp> <network>: start the relay for one session of the agent, with a new
# placeholder; sets RELAY_ENV, the docker args its box gets. relay_down <stamp> right after that box:
# no gate may find it. Fails, saying why, when it does not start.
relay_up() {
  RELAY_ENV=()
  relay_on || return 0
  local c="tp-relay-$2" secret="${AGENT_RELAY[1]}" key allow="" headers="" e v
  key="tp-placeholder-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  for e in "${AGENT_RELAY[@]:3}"; do
    case "$e" in *": "*) v="${e#*: }"; headers+="${e%%: *}: ${!v:-}"$'\n' ;; *) allow+="$e"$'\n' ;; esac
  done
  relay_down "$2"
  # timeout: a runner killed outright takes nothing down; the relay then ends by itself (ticket-to-pr clean: at once).
  # Long, for it counts the box's wait for room too.
  # -e RELAY_SECRET with no value: docker reads it from its environment, so it is on no command line.
  if ! { RELAY_SECRET="${!secret}" RELAY_HEADERS="$headers" docker run -d --rm --name "$c" --network bridge \
           --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges --memory 256m --pids-limit 512 \
           --add-host host.docker.internal:host-gateway \
           -v "$HERE/egress/relay.py:/opt/relay.py:ro" -v "$1/egress:/egress" \
           -e RELAY_SECRET -e RELAY_HEADERS -e "RELAY_KEY=$key" -e "RELAY_HOST=${AGENT_RELAY[0]}" -e "RELAY_ALLOW=$allow" \
           -e "UPSTREAM_PROXY=${TP_UPSTREAM_PROXY:-}" \
           "$IMAGE" timeout 72h python3 /opt/relay.py >/dev/null &&
         docker network connect --alias tp-relay "$3" "$c"; }; then
    relay_down "$2"; say "the login relay did not start"; return 1
  fi
  for _ in $(seq 1 50); do
    if docker logs "$c" 2>&1 | grep listening >/dev/null; then
      RELAY_ENV=(-e "$secret=$key"); [ -z "${AGENT_RELAY[2]}" ] || RELAY_ENV+=(-e "${AGENT_RELAY[2]}=$RELAY_ADDR")
      return 0
    fi
    sleep 0.2
  done
  say "the login relay did not start: $(docker logs "$c" 2>&1 | tail -3)"
  relay_down "$2"; return 1
}
relay_down() { docker rm -f "tp-relay-$1" >/dev/null 2>&1 || true; }
