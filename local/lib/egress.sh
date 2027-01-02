#!/usr/bin/env bash
# shellcheck disable=SC2034  # EGRESS and EGRESS_ENV are read by run.sh, which sources this file
# The box's network: no route out except an allowlist proxy (local/egress/egress.py), so a
# prompt-injected agent cannot send the code, or its own sign-in, anywhere but the hosts listed.
# Its sign-in can stay out of the box altogether: the login relay (local/lib/relay.sh).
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
# hosts. Your own $TP_HOME/allow-hosts counts in both (and in eval scoring's gate). The proxy reads the list on every connection, so switching phase is a file write.

EGRESS="${TP_EGRESS:-on}"

# Package registries: Go, Python (pip, uv), Node (npm, yarn, corepack), Dart pub. storage.googleapis.com
# serves Go module zips and pub packages; it is multi-tenant, so it is also a way out (see the design doc).
REGISTRY_HOSTS=(
  proxy.golang.org sum.golang.org vuln.go.dev storage.googleapis.com
  pypi.org files.pythonhosted.org releases.astral.sh
  registry.npmjs.org registry.yarnpkg.com repo.yarnpkg.com
  pub.dev
)

# egress_env [compose file]: env for every box behind the proxy: both cases (Dart reads lowercase, Codex
# uppercase), an explicit port, Node's own fetch made to honour it, and the agents' optional traffic off.
# The repo's services skip the proxy, which refuses plain HTTP to them: they are on the internal
# network, so skipping it reaches nothing else.
egress_env() {
  local p="http://egress:3128" np="localhost,127.0.0.1,tp-relay" svcs=""
  [ -z "${1:-}" ] || [ ! -f "$1" ] || svcs="$(compose_env docker compose -f "$1" --project-directory "$(dirname "$1")" \
    config --services 2>/dev/null | paste -sd, -)"
  np="$np${svcs:+,$svcs}"
  EGRESS_ENV=(-e "HTTPS_PROXY=$p" -e "https_proxy=$p" -e "HTTP_PROXY=$p" -e "http_proxy=$p"
    -e "NO_PROXY=$np" -e "no_proxy=$np" -e NODE_USE_ENV_PROXY=1
    -e CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 -e DISABLE_AUTOUPDATER=1
   )
}

# egress_up <run> <stamp> [compose project]: the internal network and its proxy; prints the network.
# Start the repo's services after it, with compose_up on that network. Given a project already up
# (the older way, which gave them a route out until here), the repo's services move to the internal network under their compose service names, and off every
# other one: on <proj>_default they had a route out (a database can run programs). On a failure it
# takes down what it made.
egress_up() {
  local run="$1" stamp="$2" proj="${3:-}" int="tp-int-$2" c svc n mode err
  mkdir -p "$run/egress"; : > "$run/egress/allow"; : > "$run/egress/log.jsonl"
  # inhibit_ipv4: the bridge gets no address on this machine, so a box cannot reach the host through
  # the network's gateway (any port listening on 0.0.0.0 would answer there, past the proxy).
  if ! err="$(docker network create --internal -o com.docker.network.bridge.inhibit_ipv4=true "$int" 2>&1 >/dev/null)"; then
    # Each run's network takes a /16: runs that ended without cleaning up use up Docker's pools.
    if printf '%s' "$err" | grep -qiE 'address pool|fully subnetted'; then
      say "Docker has no free network address pools (left over from earlier runs): run \`ticket-to-pr clean\` (or \`docker rm -f \$(docker ps -aq -f name=tp-egress- -f name=tp-relay-); docker network prune\`)"
    else
      say "could not create the internal network $int: $err (Docker 26 or later is needed)"
    fi
    return 1
  fi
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
    docker logs "tp-egress-$stamp" 2>&1 | grep listening >/dev/null && { printf '%s' "$int"; return 0; }
    sleep 0.2
  done
  say "the egress proxy did not start: $(docker logs "tp-egress-$stamp" 2>&1 | tail -3)"
  egress_down "$run" "$stamp" "$proj"; return 1
}

# compose_up <compose file> <project> <repo dir> [network]: start the repo's services, locked, and
# print the network the boxes join (compose_check first: a refusal starts nothing). Published ports are
# dropped (boxes reach services by name). With <network> (egress_up's), every service is attached to it
# alone from the start, so none ever has a route out. Non-zero on a refusal or when a service does not
# come up after two tries (services_try): the run must stop.
compose_up() {
  local file="$1" proj="$2" repo="$3" net="${4:-}" cfg locked st
  cfg="$(compose_check "$file" "$proj" "$repo")" || return 1
  printf '%s' "$cfg" | jq -r '.services | to_entries[] | select(.value.ports)
    | "service \(.key): its published ports are dropped (boxes reach it by name)"' >&2
  locked="$(mktemp "${TMPDIR:-/tmp}/tp-compose.XXXXXX")"
  printf '%s' "$cfg" | jq --arg net "$net" '
    .services |= with_entries(.key as $k | .value |= (del(.ports)
      | if $net == "" or .network_mode == "none" then . else .networks = {tp_lock: {aliases: [$k]}} end))
    | if $net == "" then . else .networks = {tp_lock: {name: $net, external: true}} end' > "$locked" \
    && services_try compose_env docker compose --progress quiet -p "$proj" -f "$locked"
  st=$?
  # Two failed starts (services_try): what they started goes, as services_up's does.
  [ "$st" = 0 ] || compose_env docker compose -p "$proj" -f "$locked" down -v >/dev/null 2>&1 || true
  rm -f "$locked"
  [ "$st" = 0 ] || { say "the repo's services did not come up (docker compose up, exit $st)"; return 1; }
  printf '%s' "${net:-${proj}_default}"
}

# compose_check <compose file> <project> <repo dir>: the file rendered (docker compose config, the
# host's environment not interpolated, relative paths from the repo's .ticket-to-pr/) on stdout, or
# the refusals on stderr and non-zero. A service gets only the keys in COMPOSE_KEYS (no build: the
# host's daemon would run it outside the lock; no host namespaces, capabilities, devices, cgroup or
# security options, extra_hosts, dns or logging driver), runs a published image, and mounts nothing
# but tmpfs, the project's own volumes, and binds inside the repo that are not the repo itself and
# hold no .git (compose_path_ok); env_file, secret and config files likewise.
compose_check() {
  local file="$1" proj="$2" repo="$3" cfg bad svc what path
  cfg="$(compose_env docker compose -p "$proj" -f "$file" --project-directory "$repo/.ticket-to-pr" \
    config --format json --no-env-resolution 2>&1)" \
    || { say "the repo's compose file does not render (docker compose config): $(printf '%s' "$cfg" | tail -3)"; return 1; }
  bad="$(printf '%s' "$cfg" | jq -r --argjson ok "$COMPOSE_KEYS" "$COMPOSE_REFUSE")" \
    || { say "could not read the rendered compose file"; return 1; }
  while IFS="$(printf '\t')" read -r svc what path; do
    [ -n "$path" ] || continue
    compose_path_ok "$path" "$repo" \
      || bad="$bad${bad:+$'\n'}$svc: $what $path is the repo itself, holds a .git, is outside the repo, a link to a file, or a socket"
  done <<PATHS
$(printf '%s' "$cfg" | jq -r "$COMPOSE_PATHS")
PATHS
  if [ -n "$bad" ]; then
    say "refused .ticket-to-pr/compose.yml: a service could reach this machine past the box:"
    printf '%s\n' "$bad" | sed 's/^/  /' >&2; return 1
  fi
  printf '%s' "$cfg"
}

# compose_env <command...>: run it without this shell's environment (a compose file's ${VAR} must not
# pull a token such as CLAUDE_CODE_OAUTH_TOKEN into a service), keeping what docker itself needs.
compose_env() {
  env -i PATH="$PATH" HOME="$HOME" ${DOCKER_HOST:+DOCKER_HOST="$DOCKER_HOST"} \
    ${DOCKER_CONTEXT:+DOCKER_CONTEXT="$DOCKER_CONTEXT"} ${DOCKER_CONFIG:+DOCKER_CONFIG="$DOCKER_CONFIG"} "$@"
}

# compose_path_ok <path> <repo dir>: the path, links resolved, is inside the repo, is not the repo
# itself (its .git, the clone's whole history and config, would be in reach), has no .git part (any
# case: a Mac's disk ignores it) nor a .git anywhere below it, and is no socket. A path that does not
# exist yet (docker would create it) is judged by the part that does.
compose_path_ok() {
  local p="$1" rest="" d root
  case "$p" in /*) ;; *) return 1 ;; esac
  case "$p/" in */../*) return 1 ;; esac
  root="$(cd "$2" && pwd -P)" || return 1
  while [ ! -e "$p" ] && [ ! -L "$p" ]; do rest="/${p##*/}$rest"; p="${p%/*}"; [ -n "$p" ] || p=/; done
  [ ! -S "$p" ] || return 1
  if [ -d "$p" ]; then d="$(cd "$p" && pwd -P)" || return 1
  else [ ! -L "$p" ] || return 1; d="$(cd "$(dirname "$p")" && pwd -P)/$(basename "$p")" || return 1; fi
  case "$d$rest/" in "$root"/?*) ;; *) return 1 ;; esac
  case "$(printf '%s' "${d#"$root"}$rest/" | tr '[:upper:]' '[:lower:]')" in */.git/*) return 1 ;; esac
  [ ! -d "$d" ] || [ -z "$(find "$d" -iname .git -print 2>/dev/null | head -1)" ]
}

# The keys a service may have (the rendered form): what a database or a cache needs, nothing that
# reaches past its container. ports are dropped, networks replaced; the rest is checked below.
COMPOSE_KEYS='["image","command","entrypoint","environment","env_file","volumes","volumes_from","tmpfs",
  "healthcheck","depends_on","ports","expose","networks","network_mode","links","restart","user","working_dir",
  "hostname","domainname","init","read_only","shm_size","stop_signal","stop_grace_period","ulimits","mem_limit",
  "mem_reservation","memswap_limit","cpus","cpu_shares","cpuset","pids_limit","deploy","platform","pull_policy",
  "tty","stdin_open","labels","annotations","secrets","configs","cap_drop","profiles","attach","scale"]'

# The rendered compose file's refusals, one "service: why" per line (jq, with $ok = COMPOSE_KEYS).
# shellcheck disable=SC2016  # jq, not the shell, expands these
COMPOSE_REFUSE='
  .name as $p |
  (keys[] | select(test("^(name|services|volumes|networks|secrets|configs|x-.*)$") | not) | "top-level \(.): not allowed"),
  (.services // {} | to_entries[] | .key as $s | .value as $v | (
    ($v | keys[] | select(startswith("x-") | not) | select(. as $k | $ok | index($k) | not)
      | if . == "build" then "build: not allowed, Docker on this machine would build it outside the box (use a published image)"
        else "\(.): not allowed (it reaches past the container; see docs/safety.md, Services)" end),
    ($s, ($v.hostname // "") | select(test("^(egress|tp-relay)\\.?$"; "i")) | "\(.) is a name the runner uses on the box network (pick another)"),
    (if ($v.image // "") == "" then "no image (services must run a published image)" else empty end),
    (if ($v.pull_policy // "") == "build" then "pull_policy build" else empty end),
    (if ($v.network_mode // "none") != "none" then "network_mode \($v.network_mode)" else empty end),
    (if (($v.deploy.resources.reservations.devices // []) | length) > 0 then "deploy devices" else empty end),
    (($v.volumes_from // [])[] | select(startswith("container:")) | "volumes_from \(.)"),
    (($v.volumes // [])[] | select(.type != "bind" and .type != "volume" and .type != "tmpfs") | "a \(.type) mount")
  ) | "\($s): \(.)"),
  (.volumes // {} | to_entries[] | select(.value.external or (.value.name // "\($p)_\(.key)") != "\($p)_\(.key)"
      or (.value.driver // "local") != "local" or .value.driver_opts)
    | "volume \(.key): named, external, another driver or driver_opts (another volume on this machine, or a host folder or share)"),
  (.networks // {} | to_entries[] | select(.value.external or (.value.name // "\($p)_\(.key)") != "\($p)_\(.key)"
      or (.value.driver // "bridge") != "bridge" or .value.driver_opts)
    | "network \(.key): named, external, another driver or driver_opts"),
  ((.secrets // {}), (.configs // {}) | to_entries[] | select(.value.environment or .value.external)
    | "secret or config \(.key): from this machine environment, or external")'

# The host paths the rendered compose file would read or mount: "service<TAB>what<TAB>path" (jq).
# shellcheck disable=SC2016
COMPOSE_PATHS='
  (.services // {} | to_entries[] | .key as $s | .value as $v | (
    (($v.volumes // [])[] | select(.type == "bind") | "\($s)\tbind mount\t\(.source)"),
    (($v.env_file // [])[] | "\($s)\tenv_file\t\(.path? // .)"))),
  ((.secrets // {}), (.configs // {}) | to_entries[] | select(.value.file) | "\(.key)\tfile\t\(.value.file)")'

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

# egress_list <repo hosts file> agent|gate|review: the phase's allow list, one entry per line: the
# registries, the repo's hosts (already through repo_hosts), yours, and in the agent phase its API.
# The review phase (local/lib/review.sh): yours and the reviewer's API only; it installs nothing.
egress_list() {
  [ "$2" = review ] || printf '%s\n' "${REGISTRY_HOSTS[@]}"
  [ "$2" = review ] || [ ! -f "$1" ] || grep -v '^[[:space:]]*$' "$1"
  [ ! -f "$TP_HOME/allow-hosts" ] || grep -v '^[[:space:]]*$' "$TP_HOME/allow-hosts"
  [ "$2" = gate ] || printf '%s\n' ${AGENT_HOSTS[@]+"${AGENT_HOSTS[@]}"}
}

# egress_allow <run> agent|gate|review: write the phase's allow list.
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
    (map(select(.decision=="allow")) | group_by(.host) | map("allowed \(.[0].host): \(length)x, \(map(.up)|add) B up\(if any(.[]; .ip == "unresolved-via-upstream") then " (not resolvable here: the upstream proxy chose the address)" else "" end)") | .[]),
    (map(select(.decision=="deny")) | group_by([.host // .target // "-", .reason]) | map("refused \(.[0].host // .[0].target // "-") (\(.[0].reason)): \(length)x") | .[])
  ' "$log"
}

# box_path_ok <home> <path under it>: no part of <home>/<path> is a link (nor ..). The box wrote
# <home>: a link it planted there (.codex -> this Mac's ~/.codex) would make a read, a copy back or an
# rm act on this Mac's own files. Every agent file checks with it before touching <home>.
box_path_ok() {
  local p="$1" rest="$2/" part
  [ ! -L "$p" ] || return 1
  while [ -n "$rest" ]; do
    part="${rest%%/*}"; rest="${rest#*/}"
    case "$part" in ''|.) continue ;; ..) return 1 ;; esac
    p="$p/$part"; [ ! -L "$p" ] || return 1
  done
}

# box_rm <home> <path under it>: remove it, never through a link above it (rm does not follow the
# last part itself, so a link there is removed, not its target). Warns and leaves it otherwise.
box_rm() {
  if box_path_ok "$1" "$(dirname -- "$2")"; then rm -rf "${1:?}/$2"
  else say "warning: the box left a link in the path $2 of $1: left as it is, nothing followed"; return 1; fi
}
