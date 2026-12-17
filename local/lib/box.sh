#!/usr/bin/env bash
# Shared by run.sh and live.sh: settings, messages, docker, the image, the box, the keychain and the
# per-repo services. Sourced, never run.
# shellcheck disable=SC2034  # settings are read by the scripts that source this file

TP_HOME="${TP_HOME:-$HOME/.cache/ticket-to-pr}"
IMAGE="${TP_IMAGE:-ticket-to-pr-agent:7}"   # bump when the Dockerfile changes
BOX_CACHE="${BOX_CACHE:-}"                  # per repo (repo_cache); live.sh has its own: agents must not plant code it runs
AGENT_TIMEOUT="${TP_AGENT_TIMEOUT:-3600}"   # seconds per agent attempt
GATE_TIMEOUT="${TP_GATE_TIMEOUT:-1800}"
BOX_MEMORY="${TP_BOX_MEMORY:-3g}"           # per box; a repo may ask for more in .ticket-to-pr/memory
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # local/

say() { printf '%s\n' "$*" >&2; }
die() { say "error: $*"; exit 1; }

need_docker() {
  # Prefer the runner's own colima VM (colima start ticket-to-pr), which shares $HOME. After a
  # restart it is stopped: start it, rather than fall back to another docker that may not share it.
  local vm="$HOME/.colima/ticket-to-pr"
  if [ -z "${DOCKER_HOST:-}" ] && [ -f "$vm/colima.yaml" ]; then
    if ! docker -H "unix://$vm/docker.sock" info >/dev/null 2>&1; then
      command -v colima >/dev/null 2>&1 || die "the runner's VM is stopped and colima is not installed: brew install colima"
      say "starting the runner's VM (colima start ticket-to-pr), about a minute"
      colima start ticket-to-pr >/dev/null 2>&1 || die "colima start ticket-to-pr failed: run it yourself to see why"
    fi
    export DOCKER_HOST="unix://$vm/docker.sock"
  fi
  docker info >/dev/null 2>&1 && return 0
  die "docker is not reachable. Run: colima start ticket-to-pr --cpu 4 --memory 4 --disk 60 (see local/README.md, Set up), or set DOCKER_HOST"
}

# repo_memory <dir>: the box memory a repo asks for in .ticket-to-pr/memory (e.g. 6g), unless
# TP_BOX_MEMORY is set; then make sure the runner's VM has that plus 1 GB for the repo's services.
# The VM only grows (colima restarts it, about a minute); shrink it by hand:
#   colima stop ticket-to-pr && colima start ticket-to-pr --memory 4
# repo_cache <dir> [prefix]: one tool-cache volume per repo, so an agent sees no other repo's private modules.
repo_cache() {
  [ -z "$BOX_CACHE" ] || return 0
  local top; top="$(cd "$1" && pwd -P)"
  BOX_CACHE="${2:-tp-cache}-$(printf '%s' "${top##*/}" | tr -c 'a-zA-Z0-9_.-' '-' | cut -c1-30)-$(printf '%s' "$top" | git hash-object --stdin | cut -c1-16)"
}

repo_memory() {
  local f="$1/.ticket-to-pr/memory" want
  if [ -n "${TP_BOX_MEMORY:-}" ]; then
    case "$BOX_MEMORY" in [1-9]g|[1-9][0-9]g) ;; *) die "TP_BOX_MEMORY must be a size in GB such as 6g, not '$BOX_MEMORY'" ;; esac
  elif [ -f "$f" ]; then
    want="$(tr -d ' \n' < "$f" | tr '[:upper:]' '[:lower:]')"
    case "$want" in [1-9]g|[1-9][0-9]g) BOX_MEMORY="$want" ;; *) die "$f must hold a size in GB such as 6g, not '$want'" ;; esac
  fi
  local need=$(( ${BOX_MEMORY%g} + 1 )) have
  have="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  have=$(( (have + 536870912) / 1073741824 ))   # bytes to GB, rounded
  [ "$have" -lt "$need" ] || return 0
  case "${DOCKER_HOST:-}" in *"/.colima/ticket-to-pr/"*) ;;
    *) die "this repo needs $need GB in the docker VM; it has $have GB (raise it, or set TP_BOX_MEMORY lower)" ;; esac
  say "this repo needs $need GB; the runner's VM has $have GB: restarting it bigger (about a minute)"
  colima stop ticket-to-pr >/dev/null 2>&1 || true
  colima start ticket-to-pr --memory "$need" >/dev/null 2>&1 || die "colima start ticket-to-pr --memory $need failed: run it yourself to see why"
}

# ca_dir: extra root certificates for the box, one .crt each (TP_CA_DIR, default $TP_HOME/ca).
# On a Mac behind Zscaler, the first run fills it from the keychain: the Mac trusts that root,
# the box would not, and every download in it would fail TLS.
ca_dir() {
  local d="${TP_CA_DIR:-$TP_HOME/ca}"
  if [ ! -d "$d" ] && command -v security >/dev/null 2>&1; then
    local pem; pem="$(security find-certificate -a -c "Zscaler Root CA" -p 2>/dev/null || true)"
    if [ -n "$pem" ]; then
      mkdir -p "$d"; printf '%s\n' "$pem" > "$d/zscaler-root.crt"
      say "found Zscaler's root certificate in the keychain: the box will trust it ($d)"
    fi
  fi
  printf '%s' "$d"
}

# ca_id <dir>: one word naming the certificates in <dir>: "none", or a hash of them.
ca_id() {
  local f
  f="$(find "$1" -maxdepth 1 -name '*.crt' -type f 2>/dev/null | sort)"
  if [ -z "$f" ]; then echo none; return; fi
  # shellcheck disable=SC2086  # one path per line, no spaces: the folder is the kit's own
  cat $f | shasum -a 256 | cut -c1-16
}

# build_context <dir> <ca dir>: the image's build folder: the Dockerfile and the certificates.
build_context() {
  mkdir -p "$1/ca"; cp "$HERE/Dockerfile" "$1/"
  find "$2" -maxdepth 1 -name '*.crt' -type f -exec cp {} "$1/ca/" \; 2>/dev/null || true
}

ensure_image() {
  local ca id have
  ca="$(ca_dir)"; id="$(ca_id "$ca")"
  have="$(docker image inspect -f '{{ index .Config.Labels "ticket-to-pr.ca" }}' "$IMAGE" 2>/dev/null || echo missing)"
  [ -n "$have" ] && [ "$have" != "<no value>" ] || have=none   # an image from before the label: no extra certificates
  if [ "${1:-0}" = 1 ] || [ "$have" = missing ] || [ "$have" != "$id" ]; then
    say "building $IMAGE (first run takes a few minutes)$([ "$id" = none ] || echo "; trusting the certificates in $ca")"
    local ctx; ctx="$(mktemp -d)"; build_context "$ctx" "$ca"
    docker build -q --label "ticket-to-pr.ca=$id" -t "$IMAGE" "$ctx" >/dev/null || { rm -rf "$ctx"; die "building $IMAGE failed"; }
    rm -rf "$ctx"
  fi
  ensure_cache "$BOX_CACHE"
  # Docker mounts an empty folder when the VM does not share a path: check that it does.
  mkdir -p "$TP_HOME"; local mark; mark="$(mktemp "$TP_HOME/.mount-check.XXXXXX")"
  docker run --rm -v "$TP_HOME:/tp" "$IMAGE" test -f "/tp/$(basename "$mark")" || {
    rm -f "$mark"; die "the docker VM does not share $TP_HOME with containers (colima shares \$HOME by default; check the profile's mounts)"; }
  rm -f "$mark"
}

# ensure_cache <volume>: a docker volume for the tool caches, owned by this Mac's user.
ensure_cache() {
  docker volume create "$1" >/dev/null
  docker run --rm --user 0 -v "$1:/cache" "$IMAGE" chown "$(id -u):$(id -g)" /cache
}

# box <name> <workdir> <home> <network> <timeout> [docker args...] -- <command...>
# A container that sees only <workdir> at /work and <home>. The clone's own .git is masked by a
# throwaway copy taken at the base commit, so nothing the box does to git reaches this Mac's git.
box() {
  local name="$1" work="$2" home="$3" net="$4" limit="$5"; shift 5
  local scratch="$home.git" ids="$home.ids"
  rm -rf "$scratch"; cp -R "$work/.git" "$scratch"
  # A passwd and group entry for the box's uid: tools that look up the user (Go's os/user, psql,
  # ssh) fail on a uid with none.
  mkdir -p "$ids"
  printf 'root:x:0:0:root:/root:/bin/sh\nagent:x:%s:%s:agent:/home/agent:/bin/bash\n' "$(id -u)" "$(id -g)" > "$ids/passwd"
  printf 'root:x:0:\nagent:x:%s:\n' "$(id -g)" > "$ids/group"
  local extra=()
  while [ "$1" != -- ]; do extra+=("$1"); shift; done; shift
  local status=0
  docker run --rm --name "$name" --init \
    --user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges \
    --network "$net" --memory "$BOX_MEMORY" --pids-limit 2048 \
    -v "$work:/work" -v "$scratch:/work/.git" \
    -v "$home:/home/agent" -e HOME=/home/agent -e USER=agent \
    -v "$ids/passwd:/etc/passwd:ro" -v "$ids/group:/etc/group:ro" \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
    -v "$BOX_CACHE:/cache" \
    ${extra[@]+"${extra[@]}"} \
    "$IMAGE" timeout --kill-after=30 "$limit" "$@" || status=$?
  rm -rf "$scratch" "$ids"
  return $status
}


keychain() { security find-generic-password -s ticket-to-pr -a "$1" -w 2>/dev/null; }

# services_up <compose file> <project>: start the repo's services (no keys) and print the network
# the boxes join. services_down <compose file> <project> removes them and their volumes.
# A failed start is tried once more (a slow first start, an emulated image, a migration racing its
# database), and shows the services' last log lines; compose's platform warnings are always shown.
services_up() {
  local out try
  for try in 1 2; do
    if out="$(docker compose -p "$2" -f "$1" up -d --wait 2>&1)"; then
      printf '%s\n' "$out" | grep -i 'platform' >&2 || true
      printf '%s_default' "$2"; return 0
    fi
    say "the repo's services did not start (attempt $try of 2):"
    printf '%s\n' "$out" | tail -n 20 >&2
    docker compose -p "$2" -f "$1" logs --no-color --tail 20 >&2 2>&1 || true
  done
  services_down "$1" "$2"; return 1
}
services_down() { docker compose -p "$2" -f "$1" down -v >/dev/null 2>&1 || true; }
