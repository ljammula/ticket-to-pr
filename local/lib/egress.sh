#!/usr/bin/env bash
# shellcheck disable=SC2034  # EGRESS and EGRESS_ENV are read by run.sh, which sources this file
# The box's network: no route out except an allowlist proxy (local/egress/egress.py), so a
# prompt-injected agent cannot send the code, or its own sign-in, anywhere but the hosts listed.
# Sourced by run.sh, never run.
#
#   TP_EGRESS=on (default) | off      off: the old open bridge network (say why in the PR)
#   TP_UPSTREAM_PROXY=host:port       a corporate proxy the egress proxy must go through
#   .ticket-to-pr/allow-hosts         the repo's extra hosts (one per line, see egress.py), read
#                                     from the default branch, never from the agent's change; public
#                                     names only: its host:port lines are dropped (repo_hosts)
#   $TP_HOME/allow-hosts              your own extra entries, on this machine only; the one place a
#                                     host:port entry (a private host, such as a model server) may come from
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
# The repo's services move to the internal network under their compose service names, and off every
# other one: on <proj>_default they had a route out (a database can run programs). On a failure it
# takes down what it made.
egress_up() {
  local run="$1" stamp="$2" proj="${3:-}" int="tp-int-$2" c svc n mode
  mkdir -p "$run/egress"; : > "$run/egress/allow"; : > "$run/egress/log.jsonl"
  # inhibit_ipv4: the bridge gets no address on this machine, so a box cannot reach the host through
  # the network's gateway (any port listening on 0.0.0.0 would answer there, past the proxy).
  docker network create --internal -o com.docker.network.bridge.inhibit_ipv4=true "$int" >/dev/null \
    || { say "could not create the internal network $int (Docker 26 or later is needed)"; return 1; }
  if docker network inspect -f '{{json .IPAM.Config}}' "$int" | grep -q '"Gateway"'; then
    egress_down "$run" "$stamp"
    say "this Docker gave $int a gateway on the host, so the box could reach it: Docker 26 or later is needed"; return 1
  fi
  if ! { docker run -d --rm --name "tp-egress-$stamp" --network bridge \
           --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges --memory 256m \
           --add-host host.docker.internal:host-gateway \
           -v "$HERE/egress/egress.py:/opt/egress.py:ro" -v "$run/egress:/egress" \
           -e "UPSTREAM_PROXY=${TP_UPSTREAM_PROXY:-}" \
           "$IMAGE" python3 /opt/egress.py >/dev/null &&
         docker network connect --alias egress "$int" "tp-egress-$stamp"; }; then
    egress_down "$run" "$stamp"; say "the egress proxy did not start"; return 1
  fi
  if [ -n "$proj" ]; then
    for c in $(docker ps -q --filter "label=com.docker.compose.project=$proj"); do
      svc="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' "$c")"
      mode="$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$c")"
      case "$mode" in host|container:*|none)
        egress_down "$run" "$stamp" "$proj"
        say "service $svc has network_mode $mode, which the lock cannot hold: take it out of .ticket-to-pr/compose.yml"; return 1 ;;
      esac
      if ! docker network connect --alias "$svc" "$int" "$c"; then
        egress_down "$run" "$stamp" "$proj"; say "could not move service $svc to $int"; return 1
      fi
      for n in $(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$c"); do
        [ "$n" = "$int" ] || docker network disconnect -f "$n" "$c" >/dev/null \
          || { egress_down "$run" "$stamp" "$proj"; say "could not take service $svc off $n"; return 1; }
      done
    done
  fi
  for _ in $(seq 1 50); do
    docker logs "tp-egress-$stamp" 2>&1 | grep -q listening && { printf '%s' "$int"; return 0; }
    sleep 0.2
  done
  say "the egress proxy did not start: $(docker logs "tp-egress-$stamp" 2>&1 | tail -3)"
  egress_down "$run" "$stamp" "$proj"; return 1
}

# repo_hosts <file>: a repo's allow-hosts, public names only. A host:port line would let the box reach
# a private address (this machine, the LAN), and a repo's default branch must not decide that: such
# lines come only from your own $TP_HOME/allow-hosts. Each dropped line is named on stderr.
repo_hosts() {
  local line e
  while IFS= read -r line || [ -n "$line" ]; do
    e="$(printf '%s' "${line%%#*}" | tr -d '[:space:]')"
    [ -n "$e" ] || continue
    case "$e" in
      *:*) say "ignored '$e' in the repo's .ticket-to-pr/allow-hosts: a host:port (private) entry goes in $TP_HOME/allow-hosts on your machine" ;;
      *) printf '%s\n' "$e" ;;
    esac
  done < "$1"
}

# egress_list <repo hosts file> agent|gate: the phase's allow list, one entry per line: the
# registries, the repo's hosts (already through repo_hosts), yours, and in the agent phase its API.
egress_list() {
  printf '%s\n' "${REGISTRY_HOSTS[@]}"
  [ ! -f "$1" ] || grep -v '^[[:space:]]*$' "$1"
  [ ! -f "$TP_HOME/allow-hosts" ] || grep -v '^[[:space:]]*$' "$TP_HOME/allow-hosts"
  [ "$2" != agent ] || printf '%s\n' ${AGENT_HOSTS[@]+"${AGENT_HOSTS[@]}"}
}

# egress_allow <run> agent|gate: write the phase's allow list.
egress_allow() {
  { printf '# %s phase\n' "$2"; egress_list "$1/allow-hosts" "$2"; } > "$1/egress/allow.new" && mv "$1/egress/allow.new" "$1/egress/allow"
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
