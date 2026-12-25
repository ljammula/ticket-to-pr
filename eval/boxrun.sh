#!/usr/bin/env bash
# Build or test commands for an eval arm whose agent works outside the box (local/run.sh --agent
# external, or the bare arm): the command runs in the kit's box with <dir> at /work.
#
#   eval/boxrun.sh <dir> '<command>'
#
# <dir> a live factory run's work folder ($TP_HOME/runs/<stamp>-<id>/work): the command gets what
#   an in-box agent gets: that run's locked network (its egress proxy and allowlist, every host
#   logged in the run's egress/ folder) and that run's own agent cache (tp-cache-<stamp>, never the
#   shared one: run.sh removes it when the run ends). Nothing reaches the gate's cache.
# any other <dir> (the bare arm): an open network (EVAL_ARM_NET, default bridge, through EVAL_PROXY
#   as score.sh takes it) and its own cache (tp-eval-arm-cache), shared with neither the
#   factory's agents nor its gate.
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"
dir="$(cd "${1:?usage: eval/boxrun.sh <dir> '<command>'}" && pwd)"; cmd="${2:?usage: eval/boxrun.sh <dir> '<command>'}"
# shellcheck source=local/lib/box.sh
. "$KIT/local/lib/box.sh"
# shellcheck source=local/lib/egress.sh
. "$KIT/local/lib/egress.sh"
need_docker
# Under $TP_HOME, which the docker VM shares (a mktemp folder on a Mac would mount empty).
mkdir -p "$TP_HOME/tmp"; home="$(mktemp -d "$TP_HOME/tmp/arm-home-XXXXXX")"; arm=0
# finish: on a disk that ignores case the box can write an arm's gitfile (as .GIT): the right one again, byte for byte, once the box is gone.
finish() {
  if [ "$arm" = 1 ]; then
    docker rm -f "tp-arm-$$" >/dev/null 2>&1 || :   # a signal ends this script, not the box
    printf 'gitdir: %s\n' "$(cd "$dir.git" && pwd -P)" > "$home.gitfile"
    { [ -f "$dir/.git" ] && [ ! -L "$dir/.git" ] && cmp -s "$home.gitfile" "$dir/.git"; } \
      || { git_drop "$dir" && cp "$home.gitfile" "$dir/.git"; } \
      || echo "boxrun: $dir/.git is not this folder's any more: its git directory is $dir.git" >&2
  fi
  chmod -R u+rwx "$home" "$home.git" 2>/dev/null || :
  rm -rf "$home" "$home.git" "$home.ids" "$home.gitfile" || :
}
trap finish EXIT
env_args=()
stamp="$(basename "$(dirname "$dir")" | cut -d- -f1-3)"   # run.sh names a run <stamp>-<id>, stamp = date-time-number
# One attempt of best of N (local/lib/bestof.sh) sits in <run>/attempt-<k>/ and keeps its stamp in a file.
[ ! -f "$(dirname "$dir")/stamp" ] || stamp="$(tr -cd '0-9-' < "$(dirname "$dir")/stamp")"
if [ "$(basename "$dir")" = work ] && [ -f "$(dirname "$dir")/egress/allow" ] && docker network inspect "tp-int-$stamp" >/dev/null 2>&1; then
  net="tp-int-$stamp"; egress_env "$(dirname "$dir")/compose.yml"; env_args=("${EGRESS_ENV[@]}")
  # The run's own cache, as run.sh names it (cache_drop at its end): no earlier run's leftovers.
  BOX_CACHE="tp-cache-$stamp"; ensure_cache "$BOX_CACHE" >/dev/null
  # run.sh keeps the clone's git directory beside the work folder ($run/git), not in it.
  rg="$(dirname "$dir")/git"; if [ -d "$rg" ] && [ ! -L "$rg" ]; then export BOX_GIT="$rg"; fi
  echo "boxrun: the factory run's locked network ($net)" >&2
else
  net="${EVAL_ARM_NET:-bridge}"; BOX_CACHE="${EVAL_ARM_CACHE:-tp-eval-arm-cache}"; ensure_cache "$BOX_CACHE" >/dev/null
  proxy="${EVAL_PROXY-${TP_UPSTREAM_PROXY:-${HTTPS_PROXY:-}}}"
  case "$proxy" in ''|*://*) ;; *) proxy="http://$proxy" ;; esac
  [ -z "$proxy" ] || env_args=(-e "HTTPS_PROXY=$proxy" -e "https_proxy=$proxy" -e "HTTP_PROXY=$proxy" -e "http_proxy=$proxy" -e "NO_PROXY=localhost,127.0.0.1" -e "no_proxy=localhost,127.0.0.1" -e NODE_USE_ENV_PROXY=1)
  echo "boxrun: an open network ($net)" >&2
  # The box must not reach the arm's git directory, and the agent out here uses git meanwhile: bare.sh keeps it beside the folder.
  [ ! -d "$dir/.git" ] || { echo "boxrun: $dir/.git is a folder, which a box could reach. Move it out: git init --separate-git-dir=$(printf '%q %q' "$dir.git" "$dir")" >&2; exit 1; }
  if [ -f "$dir/.git" ] && [ "$(sed -n 's/^gitdir: //p' "$dir/.git")" -ef "$dir.git" ]; then export BOX_GIT="$dir.git"; arm=1; fi
fi
box "tp-arm-$$" "$dir" "$home" "$net" "${EVAL_TIMEOUT:-1800}" ${env_args[@]+"${env_args[@]}"} -- bash -c "$cmd"
