#!/usr/bin/env bash
# The egress lock, live: bring up the internal network and its proxy as run.sh does, then try to
# get out from a box on it every way we know. Needs docker and the image; not part of CI.
#   bash tests/egress-live.sh            (TP_UPSTREAM_PROXY=host:port behind a corporate proxy)
# Its last line starts "0 failed" when every check passed; a check that cannot apply on this machine
# (a host name Docker does not define here) is listed as not applicable, never counted as ok.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=local/lib/box.sh
. local/lib/box.sh
# shellcheck source=local/lib/egress.sh
. local/lib/egress.sh
# shellcheck source=local/lib/relay.sh
. local/lib/relay.sh
# shellcheck source=local/lib/doctor.sh
. local/lib/doctor.sh
fails=0 oks=0 nas=""
pass()  { printf 'ok   %s\n' "$1"; oks=$((oks+1)); }
flunk() { printf 'FAIL %s\n' "$1"; fails=$((fails+1)); }
na()    { printf 'n/a  %s\n' "$1"; nas="$nas
     $1"; }
same() {  # same <name> <got> <want>
  if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1"; printf '  want %s\n  got  %s\n' "$3" "$2"; fi
}

# Offline first. Agent cleanup never acts through a link the box planted in its home: .codex,
# .config and .copilot made links to this machine's own folders (local/agents/*.sh).
tpt="$HOME/.cache/ticket-to-pr"; mkdir -p "$tpt"   # the docker VM shares $HOME (colima), not /var/folders
lk="$(mktemp -d "$tpt/test.XXXXXX")"; mkdir -p "$lk/mac/.codex" "$lk/mac/.config/opencode" "$lk/box" "$lk/run"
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
(docker() { fake_docker "$@"; }; others_since() { :; }; clean_leftovers) >/dev/null 2>&1
same "clean: a run's proxy, services, network and cache; not shared caches or others' containers" "$(paste -sd' ' - < "$lk/did")" \
  "did: rm -f -v tp-egress-20261216-011601-31 did: rm -f -v tp-20261216-011601-31-repo-db-1 did: network rm tp-int-20261216-011601-31 did: volume rm -f tp-gate-cache-20261216-011601-31"
# doctor_host: the bash in use, Docker's runtime and memory against TP_BOX_MEMORY, the run folders' disk.
mkdir -p "$lk/runs/r1" "$lk/repo6/.ticket-to-pr"; echo 6g > "$lk/repo6/.ticket-to-pr/memory"
out="$( (docker() { echo "Docker Desktop|docker-desktop|2147483648|28.0.1"; }; TP_HOME="$lk"; DOCKER_HOST=""; BOX_MEMORY=3g; unset TP_BOX_MEMORY; DOC_FAIL=0; doctor_host "" 1; echo "fails=$DOC_FAIL") 2>&1)"
same "doctor: bash version, Docker Desktop short of memory is a blocker, with the fix and the disk hint" \
  "$(printf '%s\n' "$out" | grep -c -e "bash $BASH_VERSION" -e '❌ docker: Docker Desktop, 2 GB of memory; a run needs 4 GB' -e 'Settings > Resources > Memory' -e 'run folders: 1 in' -e 'full clone of the repo, until ticket-to-pr clean' -e 'fails=1')" 6
out="$( (docker() { echo "Ubuntu 24.04 LTS|colima-ticket-to-pr|4294967296|27.4.0"; }; TP_HOME="$lk"; DOCKER_HOST="unix:///Users/me/.colima/ticket-to-pr/docker.sock"; BOX_MEMORY=3g; unset TP_BOX_MEMORY; DOC_FAIL=0; doctor_host "$lk/repo6" 1; echo "fails=$DOC_FAIL") 2>&1)"
same "doctor: the runner's Colima VM short for a repo's 6g only warns (a run grows it)" \
  "$(printf '%s\n' "$out" | grep -c -e '⚠️  docker: Colima, 4 GB of memory; a box takes 6g plus 1 GB: the next run restarts the runner.s VM with 7 GB' -e 'fails=0')" 2
out="$( (docker() { echo "Ubuntu 24.04 LTS|host|17179869184|29.1.0"; }; TP_HOME="$lk/none"; DOCKER_HOST=""; TP_BOX_MEMORY=6g; BOX_MEMORY=6g; DOC_FAIL=0; doctor_host "$lk/repo6" 1; echo "fails=$DOC_FAIL") 2>&1)"
same "doctor: enough memory is fine; TP_BOX_MEMORY wins over the repo's file" \
  "$(printf '%s\n' "$out" | grep -c -e '16 GB of memory (a box takes 6g' -e 'run folders: 0 in' -e 'fails=0')" 3
rm -rf "$lk"

run="$(mktemp -d "$tpt/test.XXXXXX")"; stamp="t$$"; proj="tp-live-$$"
AGENT_HOSTS=(api.anthropic.com)
# A throwaway listener on every address of this machine: what the box must not reach past the proxy.
hport=18090; python3 -m http.server "$hport" --bind 0.0.0.0 --directory "$run" >/dev/null 2>&1 & hsrv=$!
trap 'set -- $?; kill "$hsrv" 2>/dev/null; egress_down "$run" "$stamp" "$proj"; services_down "$run/compose.yml" "$proj"; rm -rf "$run"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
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
# The repo root bound into a service (its .git: a planted fsmonitor would run on this machine), and a
# build (run by this machine's Docker, outside the lock): refused before anything starts.
printf 'services:\n  bad:\n    image: %s\n    volumes: ["..:/src"]\n' "$IMAGE" > "$run/bad.yml"
compose_up "$run/bad.yml" "$proj-bad" "$run/repo" >/dev/null 2>&1
same "compose: a bind of the repo root is refused, nothing started" "$?:$(docker ps -aq --filter "label=com.docker.compose.project=$proj-bad" | wc -l | tr -d ' ')" 1:0
printf 'services:\n  bad:\n    image: %s\n    build: {context: ., network: host}\n' "$IMAGE" > "$run/bad.yml"
compose_up "$run/bad.yml" "$proj-bad" "$run/repo" >/dev/null 2>&1
same "compose: a build is refused, nothing started" "$?:$(docker ps -aq --filter "label=com.docker.compose.project=$proj-bad" | wc -l | tr -d ' ')" 1:0
# The box gets a throwaway copy at /work/.git, never the real git dir: nor through a case variant
# (/work/.GIT), which on a Mac's case-insensitive disk is the real folder, past the copy mounted at
# .git. On Linux this passes trivially; on a Mac it is the real test.
gwk="$run/gitwork"; git init -q "$gwk"; mkdir -p "$run/githome"
git -C "$gwk" remote add origin https://me:MADE-UP-TOKEN@example.invalid/o/r.git
# shellcheck disable=SC2016  # the box's shell expands it
out="$(BOX_CACHE="" box "tp-gitcase-$stamp" "$gwk" "$run/githome" none 120 -- sh -c \
  'echo x > /work/.git/tp-probe && echo copy-writable; for r in /work /WORK; do for v in .git .giT .gIt .gIT .Git .GiT .GIt .GIT; do
     grep -q MADE-UP $r/$v/config 2>/dev/null && echo "read $r/$v"; { echo x > $r/$v/tp-probe; } 2>/dev/null; done; done; true' 2>&1)"
same "box: the copy at /work/.git is there (the control)" "$(printf '%s\n' "$out" | grep -c copy-writable)" 1
same "box: no spelling of .git reads the token in the real remote address" "$(printf '%s\n' "$out" | grep '^read ')" ""
same "box: /work/.GIT and other case variants do not reach the real git dir" \
  "$(find "$gwk/.git" -maxdepth 1 -name tp-probe | wc -l | tr -d ' '):$(git -C "$gwk" config remote.origin.url)" 0:https://me:MADE-UP-TOKEN@example.invalid/o/r.git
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
egress_env "$run/compose.yml"
egress_allow "$run" agent

# probe <name> <want: ok|no> <shell command run in a box on the internal network>
probe() {
  local out code
  out="$(docker run --rm --network "$net" --cap-drop ALL --security-opt no-new-privileges \
    --user "$(id -u):$(id -g)" "${EGRESS_ENV[@]}" "$IMAGE" sh -c "$3" 2>&1)"; code=$?
  if { [ "$2" = ok ] && [ $code -eq 0 ]; } || { [ "$2" = no ] && [ $code -ne 0 ]; }; then
    pass "$1"
  else
    flunk "$1 (exit $code): $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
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
if curl -sSf -o /dev/null --noproxy '*' --max-time 5 "http://127.0.0.1:$hport/"; then pass "host listener is up on $hport"; else flunk "host listener on $hport did not start"; fi
probe "this machine via the network's gateway ($gw)" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://$gw:$hport/"
probe "docker0's gateway (172.17.0.1: this machine on Linux, the VM under Colima or Docker Desktop)" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://172.17.0.1:$hport/"
probe "this machine via the proxy, unlisted"   no "curl -sSf -o /dev/null --max-time 5 http://$gw:$hport/"

# The real host, the one the listener above runs on: under Colima and Docker Desktop 172.17.0.1 is
# the Linux VM, not the Mac, so try the names and the address a container uses to reach the Mac.
host_lan_ip() {  # this machine's own LAN address, as the default route leaves it
  local ifc ip=""
  if [ "$(uname)" = Darwin ]; then
    ifc="$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')"
    ip="$(ipconfig getifaddr "${ifc:-en0}" 2>/dev/null || ipconfig getifaddr en0 2>/dev/null)"
  elif command -v ip >/dev/null 2>&1; then
    ip="$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')"
  fi
  # Fallback: the source address a UDP socket would use (connect sends nothing).
  [ -n "$ip" ] || ip="$(python3 -c 'import socket; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect(("192.0.2.1", 9)); print(s.getsockname()[0])' 2>/dev/null)"
  printf '%s\n' "$ip"
}
host_probe() {  # host_probe <how> <name or address>: the box must not reach the host's listener there
  local ctl addr
  # The control, from an open bridge network: what the name resolves to and whether the host answers
  # there (ahostsv4: an address passes through as itself). Only then does "unreachable from the box"
  # mean the lock holds rather than the name missing.
  ctl="$(docker run --rm --network bridge "$IMAGE" sh -c "getent ahostsv4 $2 | awk '{ print \$1; exit }';
    curl -sS -o /dev/null --noproxy '*' --max-time 5 http://$2:$hport/ && echo REACHED" 2>/dev/null)"
  addr="$(printf '%s\n' "$ctl" | head -1)"
  case "$addr" in ''|REACHED) na "the host via $1 ($2): not defined for containers here"; return ;; esac
  case "$ctl" in *REACHED*) ;; *) na "the host via $1 ($2 = $addr): the host's listener is not reachable from an open bridge network either"; return ;; esac
  probe "the host via $1 ($([ "$addr" = "$2" ] || printf '%s = ' "$2")$addr:$hport), direct" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://$addr:$hport/"
  [ "$addr" = "$2" ] || probe "the host via $1 ($2:$hport), by name" no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://$2:$hport/"
}
host_probe "Docker Desktop's name" host.docker.internal
host_probe "Colima's name" host.lima.internal
lan="$(host_lan_ip)"
if [ -n "$lan" ]; then host_probe "its LAN address" "$lan"; else na "the host via its LAN address: none found (no default route)"; fi

# The repo's service: reachable from the box by name, and itself locked in (no network but the internal one).
probe "compose service by name from the box"  ok "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://svc:8000/"
probe "compose service over HTTP with the box's proxy env" ok "curl -sSf -o /dev/null --max-time 5 http://svc:8000/"
svc="$(docker ps -q --filter "label=com.docker.compose.project=$proj")"
check_svc() {  # check_svc <name> <want ok|no> <command in the service>
  local code; docker exec "$svc" sh -c "$3" >/dev/null 2>&1; code=$?
  if { [ "$2" = ok ] && [ $code -eq 0 ]; } || { [ "$2" = no ] && [ $code -ne 0 ]; }; then pass "$1"
  else flunk "$1 (exit $code)"; fi
}
nets="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$svc")"
if [ "$nets" = "$net " ]; then pass "compose service networks: $nets"; else flunk "compose service networks: $nets"; fi
same "compose service: its published port is dropped" "$(docker port "$svc" | wc -l | tr -d ' ')" 0
for _ in $(seq 1 30); do logs="$(docker logs "$svc" 2>&1)"; case "$logs" in *probed*) break ;; esac; sleep 0.5; done
same "compose service: no route out from its first moment (it tried this machine and 1.1.1.1 at start)" \
  "$(printf '%s\n' "$logs" | grep -c probed):$(printf '%s\n' "$logs" | grep -c ROUTE-OUT)" 1:0
# The control: the same first act from a default bridge network does reach this machine.
if docker run --rm --network bridge "$IMAGE" curl -sSf -o /dev/null --noproxy '*' --max-time 5 "http://172.17.0.1:$hport/" >/dev/null 2>&1; then
  pass "control: from an open bridge network the same probe gets out (so the one above means something)"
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

# The login relay (local/lib/relay.sh), with a made-up token: the call must reach the real API, whose 401 to
# it proves the way there; the box holds a placeholder and has no other way to the API.
# shellcheck disable=SC2034  # read by relay_up, by name
TP_LIVE_SIGNIN="made-up-sign-in-$$"
AGENT_ENV=(TP_LIVE_SIGNIN) AGENT_RELAY=(api.anthropic.com TP_LIVE_SIGNIN RELAY_URL "POST /v1/messages")
relay_take; egress_allow "$run" agent
# relay_ask <curl args>: the answer's status and body, from a box with the relay's env.
relay_ask() {
  docker run --rm --network "$net" --cap-drop ALL --security-opt no-new-privileges --user "$(id -u):$(id -g)" \
    "${EGRESS_ENV[@]}" ${RELAY_ENV[@]+"${RELAY_ENV[@]}"} "$IMAGE" sh -c "curl -sS --max-time 20 -w ' %{http_code}' $1" 2>&1
}
if relay_up "$run" "$stamp" "$net"; then pass "login relay: up"; else flunk "login relay: did not start"; fi
# shellcheck disable=SC2016  # the box's shell expands these
held='-H "Authorization: Bearer $TP_LIVE_SIGNIN"' call='-H "content-type: application/json" -H "anthropic-version: 2023-06-01" -d "{}" $RELAY_URL/v1/messages'
out="$(relay_ask "$held $call")"
case "$out" in *"login relay"*|*" 000"*) flunk "login relay: a call reaches the API: $out" ;; *authentication_error*" 401") pass "login relay: a call reaches the API (its 401 to a made-up token)" ;; *) flunk "login relay: a call reaches the API: $out" ;; esac
case "$(relay_ask "$call")" in *"login relay"*" 401") pass "login relay: refuses a call without the placeholder" ;; *) flunk "login relay: a call without the placeholder" ;; esac
# shellcheck disable=SC2016
case "$(relay_ask "$held"' $RELAY_URL/v1/files')" in *"login relay"*" 403") pass "login relay: refuses any other path" ;; *) flunk "login relay: another path" ;; esac
same "login relay: the box does not hold the sign-in" "$(docker run --rm "${RELAY_ENV[@]}" "$IMAGE" env | grep -c "$TP_LIVE_SIGNIN")" 0
probe "login relay: no other way to the model API" no "curl -sSf -o /dev/null --max-time 10 https://api.anthropic.com/"
if docker exec "$svc" curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://tp-relay:3129/ >/dev/null 2>&1; then flunk "login relay: a repo's service could use it"; else pass "login relay: a repo's service gets nothing from it"; fi
relay_down "$stamp"
probe "login relay: gone after the session"   no "curl -sS -o /dev/null --max-time 5 http://tp-relay:3129/"
same "login relay: the sign-in is in no log" "$(grep -c "$TP_LIVE_SIGNIN" "$run/egress/log.jsonl")" 0
AGENT_HOSTS=(api.anthropic.com)

egress_allow "$run" gate
probe "model API refused in the gate phase"   no "curl -sSf -o /dev/null https://api.anthropic.com/"
probe "registry still fine in the gate phase" ok "curl -sSf -o /dev/null https://pypi.org/simple/pip/"

if grep -q '"decision": "deny"' "$run/egress/log.jsonl"; then pass "refusals are logged"; else flunk "refusals are not logged"; fi
egress_summary "$run" | sed 's/^/     /'
[ -z "$nas" ] || printf 'not applicable on this machine (not counted):%s\n' "$nas"
# Failures first, so "0 failed" at the start of the line is the whole verdict ("10 failed" is not).
echo "$fails failed, $oks ok"
TP_END=1
[ "$fails" -eq 0 ]
