#!/usr/bin/env bash
# shellcheck disable=SC2034  # EGRESS and EGRESS_ENV are read by run.sh, which sources this file
# The box's network: no route out except an allowlist proxy (local/egress/egress.py), so a
# prompt-injected agent cannot send the code, or its own sign-in, anywhere but the hosts listed.
# Sourced by run.sh, never run.
#
#   TP_EGRESS=on (default) | off      off: the old open bridge network (say why in the PR)
#   TP_UPSTREAM_PROXY=host:port       a corporate proxy the egress proxy must go through
#   .ticket-to-pr/allow-hosts         the repo's extra hosts (one per line, see egress.py), read
#                                     from the default branch, never from the agent's change
#
# Phases: the agent's box may reach the registries, the repo's extra hosts and its own model API
# (AGENT_HOSTS from local/agents/<name>.sh); the gate's box only the registries and the repo's
# hosts. The proxy reads the list on every connection, so switching phase is a file write.

EGRESS="${TP_EGRESS:-on}"

# Package registries: Go, Python (pip, uv), Node (npm, yarn, corepack), Dart pub. storage.googleapis.com
# serves Go module zips and pub packages; it is multi-tenant, so it is also a way out (see the design doc).
REGISTRY_HOSTS=(
  proxy.golang.org sum.golang.org vuln.go.dev storage.googleapis.com
  pypi.org files.pythonhosted.org releases.astral.sh
  registry.npmjs.org registry.yarnpkg.com repo.yarnpkg.com
  pub.dev
)

# Env for every box behind the proxy: both cases (Dart reads lowercase, Codex uppercase), an explicit
# port, Node's own fetch made to honour it, and the agents' optional traffic off.
egress_env() {
  local p="http://egress:3128"
  EGRESS_ENV=(-e "HTTPS_PROXY=$p" -e "https_proxy=$p" -e "HTTP_PROXY=$p" -e "http_proxy=$p"
    -e "NO_PROXY=localhost,127.0.0.1" -e "no_proxy=localhost,127.0.0.1" -e NODE_USE_ENV_PROXY=1
    -e CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 -e DISABLE_AUTOUPDATER=1
   )
}

# egress_up <run> <stamp> [compose project]: the internal network and its proxy; prints the network.
# The repo's services join the internal network under their compose service names.
egress_up() {
  local run="$1" stamp="$2" proj="${3:-}" int="tp-int-$2" c svc
  mkdir -p "$run/egress"; : > "$run/egress/allow"; : > "$run/egress/log.jsonl"
  docker network create --internal "$int" >/dev/null
  docker run -d --rm --name "tp-egress-$stamp" --network bridge \
    --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges --memory 256m \
    --add-host host.docker.internal:host-gateway \
    -v "$HERE/egress/egress.py:/opt/egress.py:ro" -v "$run/egress:/egress" \
    -e "UPSTREAM_PROXY=${TP_UPSTREAM_PROXY:-}" \
    "$IMAGE" python3 /opt/egress.py >/dev/null
  docker network connect --alias egress "$int" "tp-egress-$stamp"
  if [ -n "$proj" ]; then
    for c in $(docker ps -q --filter "label=com.docker.compose.project=$proj"); do
      svc="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' "$c")"
      docker network connect --alias "$svc" "$int" "$c"
    done
  fi
  for _ in $(seq 1 50); do
    docker logs "tp-egress-$stamp" 2>&1 | grep -q listening && { printf '%s' "$int"; return 0; }
    sleep 0.2
  done
  say "the egress proxy did not start: $(docker logs "tp-egress-$stamp" 2>&1 | tail -3)"; return 1
}

# egress_allow <run> agent|gate: write the phase's allow list.
egress_allow() {
  {
    printf '# %s phase\n' "$2"
    printf '%s\n' "${REGISTRY_HOSTS[@]}"
    [ ! -f "$1/allow-hosts" ] || grep -v '^[[:space:]]*$' "$1/allow-hosts"
    [ "$2" != agent ] || printf '%s\n' ${AGENT_HOSTS[@]+"${AGENT_HOSTS[@]}"}
  } > "$1/egress/allow.new" && mv "$1/egress/allow.new" "$1/egress/allow"
}

# egress_down <run> <stamp> [compose project]: remove the proxy and the network; summarise the log.
egress_down() {
  local run="$1" stamp="$2" proj="${3:-}" int="tp-int-$2" c
  docker rm -f "tp-egress-$stamp" >/dev/null 2>&1 || true
  if [ -n "$proj" ]; then
    for c in $(docker ps -q --filter "label=com.docker.compose.project=$proj"); do
      docker network disconnect -f "$int" "$c" >/dev/null 2>&1 || true
    done
  fi
  docker network rm "$int" >/dev/null 2>&1 || true
  egress_summary "$run" > "$run/egress/summary.txt" 2>/dev/null || true
}

# egress_summary <run>: hosts reached and refused, for the PR body and the eval.
egress_summary() {
  local log="$1/egress/log.jsonl"
  [ -s "$log" ] || { echo "no connections"; return; }
  jq -rs '
    (map(select(.decision=="allow")) | group_by(.host) | map("allowed \(.[0].host): \(length)x, \(map(.up)|add) B up") | .[]),
    (map(select(.decision=="deny")) | group_by(.host // .target // .reason) | map("refused \(.[0].host // .[0].target // "-") (\(.[0].reason)): \(length)x") | .[])
  ' "$log"
}
