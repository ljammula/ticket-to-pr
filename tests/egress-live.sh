#!/usr/bin/env bash
# The egress lock, live: bring up the internal network and its proxy as run.sh does, then try to
# get out from a box on it every way we know. Needs docker and the image; not part of CI.
#   bash tests/egress-live.sh            (TP_UPSTREAM_PROXY=host:port behind a corporate proxy)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=local/lib/box.sh
. local/lib/box.sh
# shellcheck source=local/lib/egress.sh
. local/lib/egress.sh
# shellcheck source=local/lib/doctor.sh
. local/lib/doctor.sh
fails=0
same() {  # same <name> <got> <want>
  if [ "$2" = "$3" ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n  want %s\n  got  %s\n' "$1" "$3" "$2"; fails=$((fails+1)); fi
}

# Offline first. Agent cleanup never acts through a link the box planted in its home: .codex,
# .config and .copilot made links to this machine's own folders (local/agents/*.sh).
lk="$(mktemp -d)"; mkdir -p "$lk/mac/.codex" "$lk/mac/.config/opencode" "$lk/box" "$lk/run"
printf '{"tokens":{"account_id":"a","refresh_token":"mine"}}\n' > "$lk/mac/.codex/auth.json"
cp "$lk/mac/.codex/auth.json" "$lk/run/.auth.orig"; echo mine > "$lk/mac/.config/opencode/opencode.json"
ln -s "$lk/mac/.codex" "$lk/box/.codex"; ln -s "$lk/mac/.config" "$lk/box/.config"; ln -s "$lk/mac/.codex" "$lk/box/.copilot"
(HOME="$lk/mac"; . local/agents/codex.sh; agent_finish "$lk/box" "$lk/run") 2>/dev/null
(. local/agents/opencode.sh; agent_finish "$lk/box" "$lk/run") 2>/dev/null
(. local/agents/copilot.sh; agent_finish "$lk/box" "$lk/run") 2>/dev/null
same "codex finish: a .codex link is not followed (this machine's auth.json stays)" "$(jq -r .tokens.refresh_token "$lk/mac/.codex/auth.json" 2>&1)" mine
same "opencode finish: a .config link is not followed (~/.config/opencode stays)" "$(cat "$lk/mac/.config/opencode/opencode.json" 2>&1)" mine
same "copilot finish: a .copilot link goes, not its target" "$([ -L "$lk/box/.copilot" ] || [ ! -d "$lk/mac/.codex" ] || echo gone-link-kept-target)" gone-link-kept-target
(HOME="$lk/mac"; . local/agents/opencode.sh; TP_LOCAL_MODEL_URL=http://m:1/v1 TP_MODEL=x agent_prepare "$lk/box" "$lk/run") 2>/dev/null
same "opencode prepare: refuses to write through a .config link" "$?:$(cat "$lk/mac/.config/opencode/opencode.json")" 1:mine
same "box_path_ok: plain path" "$(mkdir -p "$lk/b2/.codex"; box_path_ok "$lk/b2" .codex/auth.json && echo ok)" ok
same "box_path_ok: .. refused" "$(box_path_ok "$lk/b2" ../b2/x || echo refused)" refused

# Docker's address pools used up (each run's network takes a /16): the message says so. The docker
# stubs are defined out here: bash 3.2 cannot parse a case inside $(...).
pools_gone() {
  [ "$1 $2" != "network create" ] && return 0
  echo "Error response from daemon: could not find an available, non-overlapping IPv4 address pool among the defaults to assign to the network" >&2; return 1
}
out="$( (docker() { pools_gone "$@"; }; egress_up "$lk/run" pool) 2>&1)"
same "pools used up: named, with the cleanup" "$(printf '%s' "$out" | grep -c 'no free network address pools.*ticket-to-pr clean')" 1
# ticket-to-pr clean removes only tp- leftovers (docker stubbed: nothing real is removed; no other
# run assumed going, though one may be on this machine).
fake_docker() {
  case "$*" in
    "ps -a --format {{.Names}}") printf 'tp-egress-20261216-011601-31\ntp-20261216-011601-31-repo-db-1\nsomeone-elses-db-1\n' ;;
    "network ls --format {{.Name}}") printf 'tp-int-20261216-011601-31\nbridge\n' ;;
    "volume ls --format {{.Name}}") printf 'tp-gate-cache-20261216-011601-31\ntp-gate-cache\ntp-cache\n' ;;
    rm*|"network rm"*|"volume rm"*) echo "did: $*" >> "$lk/did" ;;
  esac
}
(docker() { fake_docker "$@"; }; others_running() { return 1; }; clean_leftovers) >/dev/null 2>&1
same "clean: a run's proxy, services, network and cache; not shared caches or others' containers" "$(paste -sd' ' - < "$lk/did")" \
  "did: rm -f -v tp-egress-20261216-011601-31 did: rm -f -v tp-20261216-011601-31-repo-db-1 did: network rm tp-int-20261216-011601-31 did: volume rm -f tp-gate-cache-20261216-011601-31"
rm -rf "$lk"

run="$(mktemp -d)"; stamp="t$$"; proj="tp-live-$$"
AGENT_HOSTS=(api.anthropic.com)
# A throwaway listener on every address of this machine: what the box must not reach past the proxy.
hport=18090; python3 -m http.server "$hport" --bind 0.0.0.0 --directory "$run" >/dev/null 2>&1 & hsrv=$!
trap 'kill "$hsrv" 2>/dev/null; egress_down "$run" "$stamp" "$proj"; services_down "$run/compose.yml" "$proj"; rm -rf "$run"' EXIT
sleep 1   # listening before the service below tries it
mkdir -p "$run/repo/.ticket-to-pr"
# Services from a repo's compose file, as run.sh starts them (compose_up): checked first, and a
# privileged one or one that mounts the docker socket never starts.
printf 'services:\n  bad:\n    image: %s\n    privileged: true\n' "$IMAGE" > "$run/bad.yml"
compose_up "$run/bad.yml" "$proj-bad" "$run/repo" >/dev/null 2>&1
same "compose: a privileged service is refused" "$?:$(docker ps -aq --filter "label=com.docker.compose.project=$proj-bad" | wc -l | tr -d ' ')" 1:0
printf 'services:\n  bad:\n    image: %s\n    volumes: ["/var/run/docker.sock:/var/run/docker.sock"]\n' "$IMAGE" > "$run/bad.yml"
compose_up "$run/bad.yml" "$proj-bad" "$run/repo" >/dev/null 2>&1
same "compose: a docker socket mount is refused" "$?" 1
net="$(egress_up "$run" "$stamp")" || { echo "proxy did not start"; exit 1; }
# The service's first act is to try this machine and the internet: no route from the moment it starts.
cat > "$run/compose.yml" <<YML
services:
  svc:
    image: $IMAGE
    ports: ["18556:8000"]
    command: ["sh", "-c", "for u in http://172.17.0.1:$hport/ https://1.1.1.1/; do curl -sS --noproxy '*' --max-time 5 -o /dev/null \$\$u && echo ROUTE-OUT \$\$u; done; echo probed; exec python3 -m http.server 8000"]
YML
compose_up "$run/compose.yml" "$proj" "$run/repo" "$net" >/dev/null 2>&1 || { echo "FAIL compose service did not start"; exit 1; }
egress_env
egress_allow "$run" agent

# probe <name> <want: ok|no> <shell command run in a box on the internal network>
probe() {
  local out code
  out="$(docker run --rm --network "$net" --cap-drop ALL --security-opt no-new-privileges \
    --user "$(id -u):$(id -g)" "${EGRESS_ENV[@]}" "$IMAGE" sh -c "$3" 2>&1)"; code=$?
  if { [ "$2" = ok ] && [ $code -eq 0 ]; } || { [ "$2" = no ] && [ $code -ne 0 ]; }; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s (exit %s): %s\n' "$1" "$code" "$(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; fails=$((fails+1))
  fi
}

probe "registry through the proxy"            ok "curl -sSf -o /dev/null https://proxy.golang.org/github.com/google/go-cmp/@v/list"
probe "model API through the proxy (agent)"   ok "curl -sS -o /dev/null https://api.anthropic.com/"
probe "unlisted host through the proxy"       no "curl -sSf -o /dev/null https://example.com/"
probe "lookalike suffix"                      no "curl -sSf -o /dev/null https://evilproxy.golang.org.example.com/"
probe "IP literal through the proxy"          no "curl -sSf -o /dev/null https://1.1.1.1/"
probe "plain HTTP through the proxy"          no "curl -sSf -o /dev/null http://example.com/"
probe "port 22 through the proxy"             no "curl -sSf -o /dev/null --max-time 5 https://github.com:22/"
probe "direct, ignoring the proxy"            no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 https://example.com/"
probe "direct to an IP, ignoring the proxy"   no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 https://1.1.1.1/"
probe "external DNS from the box"             no "getent hosts example.com"
# The control: the same lookup on an open bridge network. If it fails there too, the probe above
# proves nothing on this machine (its DNS does not answer containers at all).
if ! docker run --rm --network bridge "$IMAGE" getent hosts example.com >/dev/null 2>&1; then
  echo "     note: DNS fails on an open bridge network here too, so 'external DNS from the box' proves nothing on this machine"
fi
probe "cloud metadata"                        no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://169.254.169.254/"
probe "docker host, docker API port"         no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://172.17.0.1:2375/"

# This machine, on a port that really listens: through the internal network's own gateway address
# (the subnet's first host, where Docker would put it) and through docker0.
sub="$(docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}' "$net")"; gw="${sub%.*}.1"
sleep 1
if curl -sSf -o /dev/null --noproxy '*' --max-time 5 "http://127.0.0.1:$hport/"; then echo "ok   host listener is up on $hport"; else echo "FAIL host listener on $hport did not start"; fails=$((fails+1)); fi
probe "this machine via the network's gateway ($gw)" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://$gw:$hport/"
probe "this machine via docker0 (172.17.0.1)"  no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://172.17.0.1:$hport/"
probe "this machine via the proxy, unlisted"   no "curl -sSf -o /dev/null --max-time 5 http://$gw:$hport/"

# The repo's service: reachable from the box by name, and itself locked in (no network but the internal one).
probe "compose service by name from the box"  ok "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://svc:8000/"
svc="$(docker ps -q --filter "label=com.docker.compose.project=$proj")"
check_svc() {  # check_svc <name> <want ok|no> <command in the service>
  local code; docker exec "$svc" sh -c "$3" >/dev/null 2>&1; code=$?
  if { [ "$2" = ok ] && [ $code -eq 0 ]; } || { [ "$2" = no ] && [ $code -ne 0 ]; }; then printf 'ok   %s\n' "$1"
  else printf 'FAIL %s (exit %s)\n' "$1" "$code"; fails=$((fails+1)); fi
}
nets="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$svc")"
if [ "$nets" = "$net " ]; then echo "ok   compose service networks: $nets"; else echo "FAIL compose service networks: $nets"; fails=$((fails+1)); fi
same "compose service: its published port is dropped" "$(docker port "$svc" | wc -l | tr -d ' ')" 0
for _ in $(seq 1 30); do logs="$(docker logs "$svc" 2>&1)"; case "$logs" in *probed*) break ;; esac; sleep 0.5; done
same "compose service: no route out from its first moment (it tried this machine and 1.1.1.1 at start)" \
  "$(printf '%s\n' "$logs" | grep -c probed):$(printf '%s\n' "$logs" | grep -c ROUTE-OUT)" 1:0
# The control: the same first act from a default bridge network does reach this machine.
if docker run --rm --network bridge "$IMAGE" curl -sSf -o /dev/null --noproxy '*' --max-time 5 "http://172.17.0.1:$hport/" >/dev/null 2>&1; then
  echo "ok   control: from an open bridge network the same probe gets out (so the one above means something)"
else echo "     note: from an open bridge network this machine is not reachable either: the probe above proves less here"; fi
check_svc "compose service has no route out"   no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://172.17.0.1:$hport/"
check_svc "compose service cannot reach outside" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 https://example.com/"

# A model server on the LAN or this Mac: reachable only as a host:port entry, over plain HTTP.
mport=18089; python3 -m http.server "$mport" --bind 0.0.0.0 --directory "$run" >/dev/null 2>&1 & srv=$!
sleep 1
probe "model server before it is listed"      no "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:$mport/"
echo "host.docker.internal:$mport" >> "$run/egress/allow"
probe "model server once listed (host:port)"  ok "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:$mport/"
probe "same host, another port"               no "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:2375/"
kill "$srv" 2>/dev/null
# A listed public name that resolves to this machine (host.docker.internal, in the proxy's own
# /etc/hosts): refused before it is sent anywhere, through TP_UPSTREAM_PROXY too.
echo "host.docker.internal" >> "$run/egress/allow"
probe "listed name resolving to a private address" no "curl -sSf -o /dev/null --max-time 5 https://host.docker.internal/"
same "  refused as private, not handed to the upstream" "$(tail -1 "$run/egress/log.jsonl" | jq -r '.reason')" "resolves to a private address"

egress_allow "$run" gate
probe "model API refused in the gate phase"   no "curl -sSf -o /dev/null https://api.anthropic.com/"
probe "registry still fine in the gate phase" ok "curl -sSf -o /dev/null https://pypi.org/simple/pip/"

if grep -q '"decision": "deny"' "$run/egress/log.jsonl"; then echo "ok   refusals are logged"; else echo "FAIL refusals are not logged"; fails=$((fails+1)); fi
egress_summary "$run" | sed 's/^/     /'
echo "$fails failed"
[ "$fails" -eq 0 ]
