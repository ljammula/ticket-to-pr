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
fails=0
run="$(mktemp -d)"; stamp="t$$"
AGENT_HOSTS=(api.anthropic.com)
net="$(egress_up "$run" "$stamp")" || { echo "proxy did not start"; exit 1; }
egress_env
trap 'egress_down "$run" "$stamp"; rm -rf "$run"' EXIT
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
probe "cloud metadata"                        no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://169.254.169.254/"
probe "docker host gateway"                   no "curl -sSf -o /dev/null --noproxy '*' --max-time 5 http://172.17.0.1:2375/"

# A model server on the LAN or this Mac: reachable only as a host:port entry, over plain HTTP.
mport=18089; python3 -m http.server "$mport" --bind 0.0.0.0 --directory "$run" >/dev/null 2>&1 & srv=$!
sleep 1
probe "model server before it is listed"      no "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:$mport/"
echo "host.docker.internal:$mport" >> "$run/egress/allow"
probe "model server once listed (host:port)"  ok "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:$mport/"
probe "same host, another port"               no "curl -sSf -o /dev/null --max-time 5 http://host.docker.internal:2375/"
kill "$srv" 2>/dev/null

egress_allow "$run" gate
probe "model API refused in the gate phase"   no "curl -sSf -o /dev/null https://api.anthropic.com/"
probe "registry still fine in the gate phase" ok "curl -sSf -o /dev/null https://pypi.org/simple/pip/"

if grep -q '"decision": "deny"' "$run/egress/log.jsonl"; then echo "ok   refusals are logged"; else echo "FAIL refusals are not logged"; fails=$((fails+1)); fi
egress_summary "$run" | sed 's/^/     /'
echo "$fails failed"
[ "$fails" -eq 0 ]
