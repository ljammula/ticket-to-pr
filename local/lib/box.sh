#!/usr/bin/env bash
# Shared by run.sh and live.sh: settings, messages, docker, the image, the box, the keychain and the
# per-repo services. Sourced, never run.
# shellcheck disable=SC2034  # settings are read by the scripts that source this file

TP_HOME="${TP_HOME:-$HOME/.cache/ticket-to-pr}"
IMAGE="${TP_IMAGE:-ticket-to-pr-agent:9}"   # bump when the Dockerfile changes
BOX_CACHE="${BOX_CACHE:-}"                  # per repo (repo_cache) for live.sh: agents must not plant code it runs
AGENT_CACHE_MODE="${TP_AGENT_CACHE:-run}"   # a ticket's agent box (agent_cache): its own unless shared
GATE_CACHE_MODE="${TP_GATE_CACHE:-run}"     # the gate's (gate_cache): never mounted in an agent's box
AGENT_TIMEOUT="${TP_AGENT_TIMEOUT:-3600}"   # seconds per agent attempt
GATE_TIMEOUT="${TP_GATE_TIMEOUT:-1800}"
BOX_CPUS="${TP_BOX_CPUS:-}"                # cores per box; empty: every core of the VM (config_apply)
BOX_MEMORY="${TP_BOX_MEMORY:-3g}"           # per box; also a setting of .ticket-to-pr/config (config_apply)
ROOM_WAIT="${TP_BOX_WAIT:-on}"              # on: a box waits until the VM has room for it (room_take); off: starts at once
ROOM_POLL="${TP_BOX_POLL:-1}"               # seconds between looks (tests shorten it)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # local/

say() { printf '%s\n' "$*" >&2; }
die() { say "error: $*"; exit 1; }
# term_text: stdin as text for the terminal: an agent's summary or a gate's log loses colour and
# cursor codes (no_ansi's pattern, redbase.sh) and every control character but newline and tab, so it
# cannot rewrite or hide what you read there; nor UTF-8's C1 controls (U+0080-009F, a terminal may
# take U+009B for ESC [) bidi marks and overrides (U+200E-200F, U+061C, U+202A-202E, U+2066-2069) and line separators (U+2028-2029), which reorder or break what you see.
term_text() {
  LC_ALL=C sed -e $'s/\x1b\\[[0-9;?]*[ -/]*[@-~]//g' -e $'s/\xc2[\x80-\x9f]//g' \
    -e $'s/\xe2\x80[\x8e\x8f\xa8-\xae]//g' -e $'s/\xe2\x81[\xa6-\xa9]//g' -e $'s/\xd8\x9c//g' | LC_ALL=C tr -d '\000-\010\013-\037\177'
}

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
  # A DOCKER_HOST you set is the docker that did not answer: setting one is no fix, checking it is.
  [ -z "${DOCKER_HOST:-}" ] || die "docker is not reachable at DOCKER_HOST=$DOCKER_HOST: check that address, or unset DOCKER_HOST to use the default docker (see local/README.md, Set up)"
  die "docker is not reachable. Run: $(docker_hint 2>/dev/null || echo 'colima start ticket-to-pr (Mac) or start the docker service (Linux)') (see local/README.md, Set up)"
}

# repo_volume <dir> <prefix>: the repo's own volume name, <prefix>-<name>-<16 hex digits of git's hash
# of its real path>, so no two repos share one (an agent would see the other's private modules).
repo_volume() {
  local top; top="$(cd "$1" && pwd -P)" || return 1
  printf '%s-%s-%s' "$2" "$(printf '%s' "${top##*/}" | tr -c 'a-zA-Z0-9_.-' '-' | cut -c1-30)" "$(printf '%s' "$top" | git hash-object --stdin | cut -c1-16)"
}
# repo_cache <dir> [prefix]: BOX_CACHE, when unset, becomes the repo's own tool-cache volume (live.sh).
repo_cache() {
  [ -z "$BOX_CACHE" ] || return 0
  BOX_CACHE="$(repo_volume "$1" "${2:-tp-cache}")"
}

# box_memory_set: whether TP_BOX_MEMORY was set: by a flag, your shell or a settings file when
# config_resolve ran, else by your shell.
box_memory_set() {
  if [ -n "${CFG_SRC_TP_BOX_MEMORY:-}" ]; then [ "$CFG_SRC_TP_BOX_MEMORY" != default ]; else [ -n "${TP_BOX_MEMORY:-}" ]; fi
}
# legacy_memory <dir>: the size in the repo's .ticket-to-pr/memory (whole GB, such as 6g), from before
# TP_BOX_MEMORY was a setting of .ticket-to-pr/config; nothing when it has none or TP_BOX_MEMORY is set.
# Fails, printing why, on a size it cannot take.
legacy_memory() {
  local f="$1/.ticket-to-pr/memory" want
  if box_memory_set || [ ! -f "$f" ]; then return 0; fi
  want="$(tr -d ' \n' < "$f" | tr '[:upper:]' '[:lower:]')"
  case "$want" in [1-9]g|[1-9][0-9]g) echo "$want" ;; *) echo "$f must hold a size in GB such as 6g, not '$want'"; return 1 ;; esac
}

# repo_memory <dir>: make sure the runner's VM has the box's memory (BOX_MEMORY: TP_BOX_MEMORY, from
# your shell or a settings file) plus 1 GB for the repo's services. A repo's old .ticket-to-pr/memory
# file (e.g. 6g) still counts when no layer sets TP_BOX_MEMORY (legacy_memory).
# The VM only grows (colima restarts it, about a minute); shrink it by hand:
#   colima stop ticket-to-pr && colima start ticket-to-pr --memory 4
repo_memory() {
  local want
  want="$(legacy_memory "$1")" || die "$want"
  if [ -n "$want" ]; then
    BOX_MEMORY="$want"; TP_BOX_MEMORY="$want"; CFG_SRC_TP_BOX_MEMORY=".ticket-to-pr/memory"   # what config_say shows
    say "TP-NOTE: box memory $want from .ticket-to-pr/memory: move it to .ticket-to-pr/config as TP_BOX_MEMORY=$want"
  fi
  local bytes need have
  room_setting
  bytes="$(mem_bytes "$BOX_MEMORY")" || die "TP_BOX_MEMORY must be a size such as 3g or 512m (k, m or g, or plain bytes), not '$BOX_MEMORY'"
  need=$(( $(gb_up "$bytes") + 1 ))   # GB, rounded up, plus 1 for the services
  have="$(vm_gb)"
  [ "$have" -lt "$need" ] || return 0
  case "${DOCKER_HOST:-}" in *"/.colima/ticket-to-pr/"*) ;;
    *) die "this repo needs $need GB in the docker VM; it has $have GB (raise it, or set TP_BOX_MEMORY lower)" ;; esac
  # A restart kills every container in the VM: never while another run is going (others_running,
  # local/lib/doctor.sh); where that cannot be told, never either.
  if ! declare -F others_running >/dev/null || others_running; then
    die "this repo needs $need GB; the runner's VM has $have GB, and restarting it bigger would stop another ticket-to-pr run that is going. When no run is going, run this again (it restarts the VM then), or now: TP_BOX_MEMORY=$(( have > 2 ? have - 1 : 1 ))g for a smaller box"
  fi
  say "this repo needs $need GB; the runner's VM has $have GB: restarting it bigger (about a minute)"
  colima stop ticket-to-pr >/dev/null 2>&1 || true
  colima start ticket-to-pr --memory "$need" >/dev/null 2>&1 || die "colima start ticket-to-pr --memory $need failed: run it yourself to see why"
}

# gb_up <bytes>: GB, rounded up. vm_gb: the docker VM's memory in GB, rounded; 0 when docker does not say.
gb_up() { echo $(( ($1 + 1073741823) / 1073741824 )); }
vm_gb() {
  local have; have="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  case "$have" in ''|*[!0-9]*) have=0 ;; esac
  echo $(( (have + 536870912) / 1073741824 ))
}

# --- a new box waits until the VM has room (TP_BOX_WAIT) ---------------------------------------------
# What runs is read from Docker alone: each box of the runner carries its memory (bytes) in the label
# ticket-to-pr.box. A box is next when it holds the lock $TP_HOME/box.lock (fd 6), which the kernel
# frees when its run dies; it waits with it until its memory, 1 GB for the services and every running
# box's fit in the VM, starts, and lets go once Docker lists its container (room_release). The wait is
# before the box's own time limit starts. Containers without the label are not the runner's: not counted.
ROOM_TEXT=""; ROOM_SAID=""; ROOM_REL=""

room_setting() { case "$ROOM_WAIT" in on|off) ;; *) die "TP_BOX_WAIT must be on or off, not '$ROOM_WAIT'" ;; esac; }

# room_say <text>: on the terminal, where the box's output goes to a log: descriptor 7 (a best-of attempt's
# parent's terminal), else 9 (run.sh keeps the terminal there), else stderr.
room_say() {
  if { : >&7; } 2>/dev/null; then printf '%s\n' "$*" >&7
  elif { : >&9; } 2>/dev/null; then printf '%s\n' "$*" >&9
  else say "$*"; fi
}

# room_vm: the docker VM's memory in GB; fails when docker does not say.
room_vm() {
  local have; have="$(docker info --format '{{.MemTotal}}' 2>/dev/null)" || return 1
  case "$have" in ''|*[!0-9]*) return 1 ;; esac
  have=$(( (have + 536870912) / 1073741824 )); [ "$have" -gt 0 ] && echo "$have"
}

# room_used: GB the running boxes take, each with its services; fails when docker cannot list them.
room_used() {
  local b n=0 list
  list="$(docker ps --filter label=ticket-to-pr.box --format '{{.Label "ticket-to-pr.box"}}' 2>/dev/null)" || return 1
  while IFS= read -r b; do
    case "$b" in ''|*[!0-9]*) continue ;; esac
    n=$(( n + $(gb_up "$b") + 1 ))
  done <<< "$list"
  echo "$n"
}

# room_try <function> <what>: the function's output, asked up to 3 times ROOM_POLL apart (said once); fails
# when it fails every time. Called as $(exec 6>&-; room_try ...): without the lock's descriptor (a redirect
# on a function call keeps a copy of it), so a run killed in a slow docker frees the lock at once.
room_try() {
  local i out
  for i in 1 2 3; do
    out="$("$1")" && { printf '%s' "$out"; return 0; }
    [ "$i" = 3 ] && break
    [ "$i" != 1 ] || room_say "docker did not tell $2: asking again"
    sleep "$ROOM_POLL"
  done
  return 1
}

# room_note <text>: what the run waits for ("" once it does not): said once on the terminal, and in the
# record for status (the parent's, for an attempt of best of N: TP_WAIT_RECORD).
room_note() {
  [ -z "$1" ] || [ -n "$ROOM_SAID" ] || { room_say "waiting for room in the VM: $1 (TP_BOX_WAIT=off to start at once)"; ROOM_SAID=1; }
  [ "$1" != "$ROOM_TEXT" ] || return 0
  ROOM_TEXT="$1"
  local rec="${TP_WAIT_RECORD:-${RUN_RECORD:-}}"
  if declare -F record_row >/dev/null && [ -f "$rec" ]; then record_row waiting "$1" >> "$rec"; fi
}

# room_take <name> <bytes>: succeeds holding the lock and room for the box; fails, holding nothing, where
# there is nothing to wait for (off, no python3, a box the VM can never hold) or the room cannot be known
# (said). Docker or python3 failing for good starts the box without the wait.
room_take() {
  room_setting
  [ "$ROOM_WAIT" = on ] && [ "${2:-0}" -gt 0 ] && command -v python3 >/dev/null 2>&1 || return 1
  local vm need used rc err; need=$(( $(gb_up "$2") + 1 ))
  vm="$(exec 6>&-; room_try room_vm "the VM's memory")" || { room_say "the room in the VM is not known: starting the box without waiting"; return 1; }
  [ "$need" -le "$vm" ] || return 1
  mkdir -p "$TP_HOME"; exec 6>>"$TP_HOME/box.lock" || return 1
  ROOM_SAID=""; ROOM_TEXT=""
  while :; do   # 11: another holds the lock; any other failure is python3's own
    rc=0
    err="$(python3 -c 'import fcntl, sys
try: fcntl.flock(6, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError: sys.exit(11)' 2>&1)" || rc=$?
    case "$rc" in
      0) break ;;
      11) room_note "another run's box starts first"; sleep "$ROOM_POLL" 6>&- ;;
      *) room_say "python3 could not take $TP_HOME/box.lock ($(printf '%s' "$err" | tail -n 1 | cut -c1-120)): starting the box without waiting"
         exec 6>&-; return 1 ;;
    esac
  done
  while :; do
    used="$(exec 6>&-; room_try room_used "what runs")" || { room_say "the room in the VM is not known: starting the box without waiting"; break; }
    [ $(( used + need )) -gt "$vm" ] || break
    room_note "$used of the VM's $vm GB are in use by running boxes, this one needs $need"; sleep "$ROOM_POLL" 6>&-
  done
  room_note ""
}

# room_release <name> <parent pid>, in the background and holding the lock: ends once Docker lists the
# container <name>, the parent is gone, or Docker has not answered 3 times (a box that started while docker
# fails cannot be seen: the next box must not wait for the whole of its life).
room_release() {
  local fails=0 out
  while kill -0 "$2" 2>/dev/null; do
    if out="$(docker ps -q --filter "name=^/$1\$" 2>/dev/null)"; then fails=0; [ -z "$out" ] || return 0
    else fails=$(( fails + 1 )); [ "$fails" -lt 3 ] || return 0; fi
    sleep 0.1 6>&-
  done
}

# room_stop: the background holder of the lock ends, and this shell's own descriptor of it closes.
room_stop() {
  exec 6>&-
  [ -z "$ROOM_REL" ] || { kill "$ROOM_REL" 2>/dev/null; wait "$ROOM_REL" 2>/dev/null; ROOM_REL=""; }
  return 0
}

# mem_bytes <size>: a memory size as docker takes it (plain bytes, or a whole number with k, m or g,
# any case, an optional b after) in bytes; fails on anything else.
mem_bytes() {
  local v n u
  v="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; n="${v%%[!0-9]*}"; u="${v#"$n"}"
  case "$n" in ''|????????????????*) return 1 ;; esac   # digits first; at most 15 of them
  n=$(( 10#$n )); [ "$n" -gt 0 ] || return 1   # 0300m is 300, not octal; 0 would mean no limit
  case "$u" in
    ''|b) echo "$n" ;; k|kb) echo $(( n * 1024 )) ;; m|mb) echo $(( n * 1048576 )) ;; g|gb) echo $(( n * 1073741824 )) ;;
    *) return 1 ;;
  esac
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
  # Docker 29 prints an empty line before a missing image's error: no newline in the answer.
  have="$( { docker image inspect -f '{{ index .Config.Labels "ticket-to-pr.ca" }}' "$IMAGE" 2>/dev/null || echo missing; } | tr -d '\n')"
  [ -n "$have" ] && [ "$have" != "<no value>" ] || have=none   # an image from before the label: no extra certificates
  if [ "${1:-0}" = 1 ] || [ "$have" = missing ] || [ "$have" != "$id" ]; then
    say "building $IMAGE (first run takes a few minutes)$([ "$id" = none ] || echo "; trusting the certificates in $ca")"
    local ctx; ctx="$(mktemp -d)"; build_context "$ctx" "$ca"
    docker build -q --label "ticket-to-pr.ca=$id" -t "$IMAGE" "$ctx" >/dev/null || { rm -rf "$ctx"; die "building $IMAGE failed"; }
    rm -rf "$ctx"
  fi
  [ -z "$BOX_CACHE" ] || ensure_cache "$BOX_CACHE"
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

# agent_cache <stamp>: the agent box's cache volume for a run. By default the run's own, dropped at
# its end (cache_drop): an agent runs the ticket's code, and a hostile ticket could otherwise plant
# code (a package, a build cache entry) that a later ticket's agent, in another repo, runs.
# TP_AGENT_CACHE=shared keeps one volume per repo (repo_volume of CACHE_REPO, which run.sh sets),
# tp-cache-<repo>-<hash>, across runs: faster, but each agent trusts what earlier tickets' agents in
# that repo left in it. Never one volume for every repo: an agent would see another's private modules.
CACHE_REPO="${CACHE_REPO:-}"
agent_cache() {
  if [ "$AGENT_CACHE_MODE" != shared ]; then printf 'tp-cache-%s' "$1"; return 0; fi
  [ -n "$CACHE_REPO" ] || { say "error: no repo for the shared cache (CACHE_REPO)"; return 1; }
  repo_volume "$CACHE_REPO" tp-cache
}

# gate_cache <stamp>: the gate's cache volume for a run, or, given <stamp>-<suffix>, for one gate run
# in it. By default fresh, and dropped at its end (cache_drop): the gate runs the change's tests,
# which could otherwise plant code (a module source, a build cache entry) that the next gate, its
# red-on-base run or a later ticket's gate trusts. TP_GATE_CACHE=shared keeps one volume per repo,
# tp-gate-cache-<repo>-<hash>, across runs: faster, but each gate trusts earlier tickets' tests.
gate_cache() {
  if [ "$GATE_CACHE_MODE" != shared ]; then printf 'tp-gate-cache-%s' "$1"; return 0; fi
  [ -n "$CACHE_REPO" ] || { say "error: no repo for the shared cache (CACHE_REPO)"; return 1; }
  repo_volume "$CACHE_REPO" tp-gate-cache
}

# gate_cache_fresh <seed> <volume>: a new volume holding what <seed> holds (the private Go modules
# loaded before any agent ran, nothing a gate wrote). Nothing to do when they are one (shared).
gate_cache_fresh() {
  [ "$1" != "$2" ] || return 0
  docker volume rm -f "$2" >/dev/null 2>&1 || true
  docker volume create "$2" >/dev/null &&
    docker run --rm --user 0 -v "$1:/seed:ro" -v "$2:/cache" "$IMAGE" \
      sh -c 'cp -a /seed/. /cache/ && chown "$0" /cache' "$(id -u):$(id -g)"
}

# cache_drop <volume>: remove a run's own cache volume; a shared one stays (a repo's: repo_volume's
# 16 hex digits end its name, which a run's stamp, digits and -g<n> or -red, never does).
cache_drop() {
  case "$1" in *-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) return 0 ;; tp-cache-*|tp-gate-cache-*) docker volume rm -f "$1" >/dev/null 2>&1 || true ;; esac
}

# box <name> <workdir> <home> <network> <timeout> [docker args...] -- <command...>
# A container that sees only <workdir> at /work and <home>. The clone's own git directory is masked by
# a throwaway copy, so nothing the box does to git reaches this Mac's git. A ticket's clone keeps its
# git directory outside <workdir>, named by BOX_GIT (never read from <workdir>'s .git, which a service
# may have rewritten to aim anywhere): the copy is mounted at /tp-git, with a read-only gitfile pointing
# there over /work/.git. Without BOX_GIT, <workdir>/.git must be a folder. The copy's remote URLs lose
# any user:token@.
# BOX_CACHE names the volume at /cache; empty, the box gets none. Sets BOX_OOM to 1 when the kernel
# killed a process in the box for memory: a test killed so exits with its runner's code, not 137.
BOX_OOM=0
BOX_WAIT=0   # 1 where a signal trap takes the box down (run.sh): see box
# Run in the box after the command: the box's count of such kills (cgroup v2, else v1) into $HOME.
# shellcheck disable=SC2016  # expanded in the box, not here
OOM_PROBE='"$@"; s=$?; k="$(sed -n "s/^oom_kill //p" /sys/fs/cgroup/memory.events /sys/fs/cgroup/memory/memory.oom_control 2>/dev/null | head -1)"; rm -rf "$HOME/.tp-oom"; echo "${k:-0}" > "$HOME/.tp-oom"; exit "$s"'
# box_env_set <name> <box args...>: succeeds when the args set <name> (-e name, -e name=..., or a name=
# line in an --env-file). Docker's -e beats --env-file, so a default must step aside for either.
box_env_set() {
  local n="$1" prev="" a f; shift
  for a in "$@"; do
    f=""
    case "$prev" in -e|--env) case "$a" in "$n"|"$n="*) return 0 ;; esac ;; --env-file) f="$a" ;; esac
    case "$a" in -e"$n"|-e"$n="*|--env="$n"|--env="$n="*) return 0 ;; --env-file=*) f="${a#--env-file=}" ;; esac
    [ -z "$f" ] || [ ! -f "$f" ] || ! grep -qE "^[[:space:]]*(export +)?$n(=|[[:space:]]*$)" "$f" || return 0
    prev="$a"
  done
  return 1
}

# cpus_error <value>: why a TP_BOX_CPUS value is no whole number above 0 (nothing, and 0, when it is one).
cpus_error() {
  case "$1" in ''|*[!0-9]*|?????*) ;; (*) [ "$((10#$1))" -gt 0 ] && return 0 ;; esac
  echo "TP_BOX_CPUS must be a whole number above 0, not '$1'"; return 1
}

# repo_cpus: stop, before any box, unless BOX_CPUS (TP_BOX_CPUS) is empty or a whole number from 1 to
# the VM's cores (when docker tells them).
repo_cpus() {
  [ -n "$BOX_CPUS" ] || return 0
  local msg vm; msg="$(cpus_error "$BOX_CPUS")" || die "$msg"
  BOX_CPUS="$((10#$BOX_CPUS))"
  vm="$(docker info --format '{{.NCPU}}' 2>/dev/null)" || vm=""
  case "$vm" in ''|*[!0-9]*) return 0 ;; esac
  [ "$BOX_CPUS" -le "$vm" ] || die "TP_BOX_CPUS is $BOX_CPUS, but the docker VM has $vm cores: set it to $vm or fewer"
}

# box_run <name> <bytes> <docker run command...>: the command, once the VM has room (room_take). The lock
# passes to a holder in the background (room_release) that lets go once Docker lists the box; the command
# gets no descriptor of it. In the foreground, but under run.sh's signal trap (BOX_WAIT=1) in the background,
# where the shell waits and a signal acts at once.
box_run() {
  local name="$1" bytes="$2" pid st=0; shift 2
  if room_take "$name" "$bytes"; then
    ( room_release "$name" "$$" ) & ROOM_REL=$!
    exec 6>&-
  fi
  if [ "${BOX_WAIT:-0}" = 1 ]; then "$@" 6>&- & pid=$!; wait "$pid" || st=$?
  else "$@" 6>&- || st=$?; fi
  room_stop
  return "$st"
}

box() {
  local name="$1" work="$2" home="$3" net="$4" limit="$5"; shift 5
  local scratch="$home.git" ids="$home.ids" gd="${BOX_GIT:-$work/.git}" gitm
  rm -rf "$scratch" "$home.gitfile"
  if [ -n "${BOX_GIT:-}" ]; then
    printf 'gitdir: /tp-git\n' > "$home.gitfile"
    gitm=(-v "$scratch:/tp-git" -v "$home.gitfile:/work/.git:ro")
  elif [ -d "$gd" ] && [ ! -L "$gd" ]; then gitm=(-v "$scratch:/work/.git")
  else say "$gd is not a folder (a link or a gitfile): no box"; return 1; fi
  cp -R "$gd" "$scratch"
  # An origin such as https://user:TOKEN@host/repo would hand the box this Mac's token.
  sed -E 's#(://)[^/@[:space:]"]*@#\1#g' "$scratch/config" > "$scratch/config.tp" && mv "$scratch/config.tp" "$scratch/config"
  # A passwd and group entry for the box's uid: tools that look up the user (Go's os/user, psql,
  # ssh) fail on a uid with none.
  mkdir -p "$ids"
  printf 'root:x:0:0:root:/root:/bin/sh\nagent:x:%s:%s:agent:/home/agent:/bin/bash\n' "$(id -u)" "$(id -g)" > "$ids/passwd"
  printf 'root:x:0:\nagent:x:%s:\n' "$(id -g)" > "$ids/group"
  local extra=()
  while [ "$1" != -- ]; do extra+=("$1"); shift; done; shift
  [ -z "$BOX_CACHE" ] || extra+=(-v "$BOX_CACHE:/cache")
  # Temp and cache files on the container's own disk: the shared folders now and then misread a
  # git object just written. The repo's own env wins.
  box_env_set TMPDIR ${extra[@]+"${extra[@]}"} || extra+=(-e TMPDIR=/tmp)
  [ -n "$BOX_CACHE" ] || box_env_set XDG_CACHE_HOME ${extra[@]+"${extra[@]}"} || extra+=(-e XDG_CACHE_HOME=/tmp/xdg)
  local status=0 drun=(docker run --rm --name "$name" --init) bytes
  bytes="$(mem_bytes "$BOX_MEMORY" 2>/dev/null)" || bytes=0
  [ "$bytes" -le 0 ] || drun+=(--label "ticket-to-pr.box=$bytes")
  # Under run.sh's signal trap (BOX_WAIT=1) docker runs in the background and the shell waits: a
  # Ctrl-C reaches the trap at once, which removes the box (docker's own client would take three).
  [ "${BOX_WAIT:-0}" != 1 ] || drun+=(--sig-proxy=false)
  if [ -n "$BOX_CPUS" ]; then   # tools read the cores from GOMAXPROCS and OMP_NUM_THREADS (nproc), not from the quota
    drun+=(--cpus "$BOX_CPUS")
    box_env_set GOMAXPROCS ${extra[@]+"${extra[@]}"} || extra+=(-e "GOMAXPROCS=$BOX_CPUS")
    box_env_set OMP_NUM_THREADS ${extra[@]+"${extra[@]}"} || extra+=(-e "OMP_NUM_THREADS=$BOX_CPUS")
  fi
  drun+=(--user "$(id -u):$(id -g)" --cap-drop ALL --security-opt no-new-privileges \
    --network "$net" --memory "$BOX_MEMORY" --pids-limit 2048 \
    -v "$work:/work" "${gitm[@]}" \
    -v "$home:/home/agent" -e HOME=/home/agent -e USER=agent \
    -v "$ids/passwd:/etc/passwd:ro" -v "$ids/group:/etc/group:ro" \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
    ${extra[@]+"${extra[@]}"} \
    "$IMAGE" sh -c "$OOM_PROBE" sh timeout --kill-after=30 "$limit" "$@")
  box_run "$name" "$bytes" "${drun[@]}" || status=$?
  rm -rf "$scratch" "$ids" "$home.gitfile"
  BOX_OOM=0
  if [ -f "$home/.tp-oom" ] && [ ! -L "$home/.tp-oom" ]; then
    case "$(head -c 20 "$home/.tp-oom")" in ''|0|*[!0-9]*) ;; *) BOX_OOM=1 ;; esac
  fi
  rm -f "$home/.tp-oom"
  return $status
}


# base_fetch <dest repo> <src repo> <src ref> <dest ref> <base>: <src ref>'s history, fetched over git's
# pack protocol (a plain clone of a local repo copies all its objects: other branches, the stash,
# commits a reset dropped, such as an old .env, and a box would read them), and the tags <base>
# holds, which a repo that versions from git tags (setuptools-scm, git describe) needs. No other
# tag or branch, no reflog. Fails unless <base> came along.
base_fetch() {
  local tags
  git -C "$1" fetch -q --no-tags "$2" "+$3:$4" && git -C "$1" cat-file -e "$5^{commit}" 2>/dev/null || return 1
  tags="$(git -C "$2" tag --merged "$5" 2>/dev/null)" || return 1
  [ -z "$tags" ] || printf '%s\n' "$tags" | sed 's#.*#+refs/tags/&:refs/tags/&#' | tr '\n' '\0' \
    | xargs -0 git -C "$1" fetch -q --no-tags "$2"
}

keychain() { security find-generic-password -s ticket-to-pr -a "$1" -w 2>/dev/null; }

# services_up <compose file> <project>: start the repo's services (no keys) and print the network
# the boxes join. services_down <compose file> <project> removes them and their volumes.
# A failed start is tried once more (a slow first start, an emulated image, a migration racing its
# database), and shows the services' last log lines; compose's platform warnings are always shown.
services_up() {
  services_try docker compose -p "$2" -f "$1" || { services_down "$1" "$2"; return 1; }
  printf '%s_default' "$2"
}
# services_try <compose command...>: <command> up -d --wait, tried twice; after a failed try, compose's
# last lines and the services' last log lines on stderr; its platform warnings always. Non-zero when
# both fail (the caller removes what they started). compose_up (egress.sh) starts the locked file so.
services_try() {
  local out try
  for try in 1 2; do
    if out="$("$@" up -d --wait 2>&1)"; then
      printf '%s\n' "$out" | grep -i 'platform' >&2 || true
      return 0
    fi
    say "the repo's services did not start (attempt $try of 2):"
    printf '%s\n' "$out" | tail -n 20 >&2
    "$@" logs --no-color --tail 20 >&2 2>&1 || true
  done
  return 1
}
services_down() { docker compose -p "$2" -f "$1" down -v >/dev/null 2>&1 || true; }
