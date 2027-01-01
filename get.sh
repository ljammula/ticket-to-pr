#!/usr/bin/env bash
# One command to install ticket-to-pr in a repo. From the repo's folder:
#   curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
# It fetches the kit (or updates it), and with --local on a Mac installs what the runner needs
# (brew: colima docker docker-compose jq gh; the colima VM "ticket-to-pr"; docker's plugin folder for
# compose), skipping anything already there, and colima and its VM when docker already answers. It stops when
# that docker does not share the folders a run needs, or Docker Desktop is installed but stopped, and says what
# to do (TICKET_TO_PR_COLIMA=1: a VM of the runner's own anyway, beside your docker).
# Then it runs install.sh with the same options; the repo defaults to the current folder.
# TICKET_TO_PR_HOME moves the kit (default ~/.ticket-to-pr); TICKET_TO_PR_REF picks a branch or tag.
set -euo pipefail

kit="${TICKET_TO_PR_HOME:-$HOME/.ticket-to-pr}"
ref="${TICKET_TO_PR_REF:-main}"
url="https://github.com/ljammula/ticket-to-pr.git"
say() { printf '==> %s\n' "$*"; }
die() { printf 'get.sh: %s\n' "$*" >&2; exit 1; }
# docker_sees <file>: the same check as local/lib/box.sh's (the kit fetched may be older than this script).
docker_sees() {
  case "$(docker create --pull never --mount "type=bind,source=$1,target=/x,readonly" ticket-to-pr-no-such-image 2>&1)" in
    *"bind source path does not exist"*|*"mounts denied"*) return 1 ;;
    *"No such image"*) return 0 ;;
    *) return 2 ;;
  esac
}

command -v git >/dev/null || die "git is not installed"

# 1. The kit: clone it, or fast-forward a clean checkout; never touch one with local changes.
if [ ! -e "$kit" ]; then
  say "fetching the kit into $kit"
  git clone -q --branch "$ref" "$url" "$kit"
elif [ -d "$kit/.git" ] || [ -f "$kit/.git" ]; then
  if [ -z "$(git -C "$kit" status --porcelain --untracked-files=no)" ] && [ "$(git -C "$kit" branch --show-current)" = "$ref" ]; then
    if git -C "$kit" pull -q --ff-only; then say "kit up to date in $kit"
    else say "kit in $kit could not fast-forward; using it as it is"; fi
  else
    say "kit in $kit has local changes or is not on $ref; using it as it is"
  fi
else
  die "$kit exists and is not a git checkout: move it, or set TICKET_TO_PR_HOME"
fi
[ -x "$kit/install.sh" ] || die "no install.sh in $kit"

# 2. The local runner's tools and VM (Mac only; elsewhere docker must already be reachable).
local_only=0
for a in "$@"; do [ "$a" = --local ] && local_only=1; done
if [ "$local_only" = 1 ] && [ "$(uname -s)" = Darwin ]; then
  command -v brew >/dev/null || die "Homebrew is needed for the local runner: see https://brew.sh"
  # A docker that already answers (Docker Desktop, OrbStack, a VM of yours) is used as it is: no colima.
  # TICKET_TO_PR_COLIMA=1 makes the runner's VM beside it, and leaves your docker the active one.
  docker_ok=0; tools=(colima docker docker-compose jq gh); start_opts=()
  if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
    if [ -n "${TICKET_TO_PR_COLIMA:-}" ]; then start_opts=(--activate=false); else docker_ok=1; tools=(docker-compose jq gh); fi
  elif [ ! -f "$HOME/.colima/ticket-to-pr/colima.yaml" ] && [ -z "${TICKET_TO_PR_COLIMA:-}" ] &&
       { [ -d /Applications/Docker.app ] || [ -d "$HOME/Applications/Docker.app" ] ||
         { command -v docker >/dev/null && grep -qx desktop-linux < <(docker context ls -q 2>/dev/null); }; }; then
    # Docker Desktop is there but stopped: a second docker VM would only compete with it.
    die "Docker Desktop is installed but not running: start it (open -a Docker), then run this again. To use a colima VM instead, run it again with TICKET_TO_PR_COLIMA=1"
  fi
  missing=()
  for t in "${tools[@]}"; do
    brew list --formula "$t" >/dev/null 2>&1 || command -v "$t" >/dev/null || missing+=("$t")
  done
  if [ "${#missing[@]}" -gt 0 ]; then say "brew install ${missing[*]}"; brew install "${missing[@]}"; fi
  # Homebrew's docker-compose is a docker plugin that docker finds only where ~/.docker/config.json
  # names Homebrew's plugin folder: a new config gets that line; one you have is yours to edit.
  plugins="$(brew --prefix)/lib/docker/cli-plugins"
  if ! docker compose version >/dev/null 2>&1 && [ -x "$plugins/docker-compose" ]; then
    if [ ! -e "$HOME/.docker/config.json" ]; then
      mkdir -p "$HOME/.docker"; printf '{\n  "cliPluginsExtraDirs": ["%s"]\n}\n' "$plugins" > "$HOME/.docker/config.json"
      say "docker compose: wrote ~/.docker/config.json with Homebrew's plugin folder"
    else
      say "docker compose does not run yet: add  \"cliPluginsExtraDirs\": [\"$plugins\"]  to ~/.docker/config.json"
    fi
  fi
  runs="${TP_HOME:-$HOME/.cache/ticket-to-pr}"
  if [ "$docker_ok" = 1 ]; then
    if [ ! -f "$HOME/.colima/ticket-to-pr/colima.yaml" ]; then
      own_vm="TICKET_TO_PR_COLIMA=1"   # the command to run, with the settings this run was given
      for v in TICKET_TO_PR_HOME TICKET_TO_PR_REF TICKET_TO_PR_BIN TP_HOME; do
        [ -z "${!v:-}" ] || own_vm="$own_vm $v=$(printf %q "${!v}")"
      done
      own_vm="$own_vm bash $(printf %q "$kit/get.sh")$(printf ' %q' "$@")"
      # A folder this docker's VM does not share comes up empty in a container: every ticket would stop.
      mkdir -p "$runs"; mark="$(mktemp "$runs/.mount-check.XXXXXX")"; hidden=""
      docker_sees "$mark" || { [ $? != 1 ] || hidden="$runs"; }
      docker_sees "$kit/local/egress/egress.py" || { [ $? != 1 ] || hidden="${hidden:+$hidden and }$kit/local/egress"; }
      rm -f "$mark"
      [ -z "$hidden" ] || die "docker answers (context $(docker context show 2>/dev/null || echo default)), but it does not share $hidden with containers, so tickets would stop. For a VM of the runner's own beside it (your docker stays as it is), run: $own_vm"
      say "docker already answers (context $(docker context show 2>/dev/null || echo default)): no colima VM made; the runner uses it"
      # The egress lock (an internal network and its proxy) is tested only on colima and native Linux.
      case "$(docker context show 2>/dev/null)" in colima*) ;; *) say "untested with this docker (Docker Desktop, OrbStack...): check the network lock with  bash $kit/tests/egress-live.sh  (its last line should start \"0 failed\")" ;; esac
      # The kit's install.sh is outside the two folders a run needs.
      if docker_sees "$kit/install.sh"; then say "this docker shares more of your Mac with containers than the two folders a run needs (often your whole home). For a VM that sees only those, run: $own_vm"; fi
    fi
  elif [ ! -f "$HOME/.colima/ticket-to-pr/colima.yaml" ]; then
    say "creating the runner's VM (colima start ticket-to-pr), a few minutes"
    # The VM sees two folders of this Mac, not your home (colima's default): the run folders, and the kit's
    # proxies, read-only. <real folder>:<the path the runner gives docker>, for a kit or cache that is a link.
    mkdir -p "$runs"
    runs="$(cd "$runs" && pwd)"; proxies="$(cd "$kit/local/egress" && pwd)"
    colima start ticket-to-pr --cpu 4 --memory 4 --disk 60 ${start_opts[@]+"${start_opts[@]}"} \
      --mount "$(cd "$runs" && pwd -P):$runs:w" --mount "$(cd "$proxies" && pwd -P):$proxies"
    [ -z "${DOCKER_HOST:-}" ] || say "DOCKER_HOST is set: runs use that docker, not this VM, until you unset it"
  fi
fi

# The command ticket-to-pr: a two-line script that runs the kit's local/run.sh. A file someone
# else put there is left alone.
if [ "$local_only" = 1 ]; then
  bin="${TICKET_TO_PR_BIN:-$HOME/.local/bin}"; cmd="$bin/ticket-to-pr"
  if [ -e "$cmd" ] && ! grep -q 'added by ticket-to-pr' "$cmd" 2>/dev/null; then
    say "kept $cmd (not ours); run tickets with $kit/local/run.sh"
  else
    mkdir -p "$bin"
    printf '#!/bin/sh\n# The ticket-to-pr command (added by ticket-to-pr get.sh). Delete this file to remove it.\nexec "%s/local/run.sh" "$@"\n' "$kit" > "$cmd"
    chmod +x "$cmd"; say "command: ticket-to-pr ($cmd)"
    # Your shell's startup file: zsh's, else bash's (a login shell's on a Mac, ~/.bashrc elsewhere).
    case "${SHELL##*/}" in zsh) rc=.zshrc ;; bash) if [ "$(uname -s)" = Darwin ]; then rc=.bash_profile; else rc=.bashrc; fi ;; *) rc=.profile ;; esac
    case ":$PATH:" in *":$bin:"*) ;;
      *) say "add it to your PATH, then open a new terminal: echo 'export PATH=\"$bin:\$PATH\"' >> ~/$rc" ;; esac
  fi
  # The ticket-to-pr skill, for the agents this Mac has (Claude Code, Codex, Copilot CLI): a link to
  # the kit's copy, so updates reach it. Anything already at that name is left alone.
  for home in "$HOME/.claude" "$HOME/.codex" "$HOME/.copilot"; do
    [ -d "$home" ] || continue
    link="$home/skills/ticket-to-pr"
    if [ -L "$link" ] && [ "$(readlink "$link")" = "$kit/skills/ticket-to-pr" ]; then continue; fi
    if [ -e "$link" ] || [ -L "$link" ]; then say "kept $link (not ours)"; continue; fi
    mkdir -p "$home/skills"; ln -s "$kit/skills/ticket-to-pr" "$link"; say "skill: $link"
  done
fi

# 3. Install into the repo: the current folder unless the last argument is a folder.
args=("$@")
last="${args[*]: -1}"; prev="${args[*]: -2:1}"
if [ "$#" -eq 0 ] || [ ! -d "$last" ] || case "$prev" in --stack|--review|--docs|--make) true ;; *) false ;; esac; then
  args+=("$PWD")
fi
# Piped from curl, stdin is the script: give install.sh the terminal so it can ask its question.
if [ ! -t 0 ] && [ -t 1 ] && (: </dev/tty) 2>/dev/null; then
  exec "$kit/install.sh" "${args[@]}" </dev/tty
fi
exec "$kit/install.sh" "${args[@]}"
