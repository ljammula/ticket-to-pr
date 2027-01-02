#!/usr/bin/env bash
# ticket-to-pr doctor: is this machine and this repo ready to run tickets? It changes nothing: each
# problem line says how to fix it. Sourced by run.sh, never run.

DOC_FAIL=0
good() { printf '✅ %s\n' "$*"; }
warn() { printf '⚠️  %s\n' "$*"; }
bad()  { printf '❌ %s\n' "$*"; DOC_FAIL=$((DOC_FAIL + 1)); }
hint() { printf '   → %s\n' "$*"; }

# install_hint <tool>...: how to install them on this OS (Homebrew on a Mac, else the system's packages).
install_hint() {
  if [ "$(uname -s)" = Darwin ]; then printf 'brew install %s' "$*"
  else printf "install %s with your system's package manager (apt-get, dnf...)" "$*"; fi
}

# docker_hint [beside]: how to get a docker that answers, on this OS. A DOCKER_HOST already set is the docker
# that did not answer, so the hint is to check it, not to set one.
# beside: another docker answers, which stays the active one.
docker_hint() {
  if [ -n "${DOCKER_HOST:-}" ]; then printf 'check that docker answers at DOCKER_HOST=%s, or unset DOCKER_HOST to use the default docker' "$DOCKER_HOST"
  elif [ "$(uname -s)" = Darwin ]; then   # shares the run folders and the kit's proxies alone, as get.sh does
    [ -z "${1:-}" ] || command -v colima >/dev/null 2>&1 || printf 'brew install colima && '
    printf 'mkdir -p "%s" && colima start ticket-to-pr --cpu 4 --memory 4 --disk 60%s --mount "%s:w" --mount "%s:%s"' \
      "$TP_HOME" "${1:+ --activate=false}" "$TP_HOME" "$(cd "$HERE/egress" && pwd -P)" "$HERE/egress"
  else printf 'start the docker service (sudo systemctl start docker) as a user that may use it (the docker group), or set DOCKER_HOST to a docker that answers'; fi
}

# gh_signed_in: gh holds a token (gh auth token, offline: github.com or GH_HOST), else is signed in to
# some host (gh auth status: GitHub Enterprise).
gh_signed_in() { gh auth token >/dev/null 2>&1 || gh auth status >/dev/null 2>&1; }

# doctor_kit: the kit's version, and whether origin has a newer one.
doctor_kit() {
  local kit="${HERE%/local}" behind
  if ! git -C "$kit" rev-parse --git-dir >/dev/null 2>&1; then warn "kit in $kit is not a git checkout: cannot tell its version"; return; fi
  if ! git -C "$kit" rev-parse -q --verify '@{u}' >/dev/null 2>&1; then
    warn "kit at $(git -C "$kit" rev-parse --short HEAD) on $(git -C "$kit" branch --show-current || echo 'no branch'), which follows no GitHub branch: cannot tell if it is current"
  elif git -C "$kit" fetch -q 2>/dev/null && behind="$(git -C "$kit" rev-list --count 'HEAD..@{u}' 2>/dev/null)"; then
    if [ "$behind" = 0 ]; then good "kit is current ($(git -C "$kit" rev-parse --short HEAD), $kit)"
    else warn "kit is $behind commit(s) behind"; hint "ticket-to-pr update"; fi
  else
    warn "kit at $(git -C "$kit" rev-parse --short HEAD); could not compare it with GitHub"
  fi
}

# doctor_command: the ticket-to-pr command is on PATH.
doctor_command() {
  if command -v ticket-to-pr >/dev/null 2>&1; then good "command ticket-to-pr on PATH"
  else warn "command ticket-to-pr is not on PATH"; hint "bash ${HERE%/local}/get.sh --local, then the PATH line it prints"; fi
}

# doctor_tools: jq, which every run needs, and gh signed in, which a run that opens PRs needs
# (--no-pr does without it).
doctor_tools() {
  if command -v jq >/dev/null 2>&1; then good "jq installed"
  else bad "jq is not installed: a run stops at the start"; hint "$(install_hint jq)"; fi
  if ! command -v gh >/dev/null 2>&1; then
    bad "gh is not installed: a run that opens PRs stops at the start"; hint "$(install_hint gh), then gh auth login (or run with --no-pr)"
  elif gh_signed_in; then good "gh is signed in"
  else bad "gh is not signed in (gh auth status): a run that opens PRs stops at the start"; hint "gh auth login (or run with --no-pr)"; fi
}

# doctor_git: git 2.43 or later reads .gitattributes from the base commit (attr.tree), not from the
# agent's files, and knows safe.bareRepository, which the runner's own git sets (a folder shaped like
# a repository is never taken for one) and INSTALL.md asks you to set; 2.45 or later is better
# (before it, the setting also stops git commands run inside a .git folder).
doctor_git() {
  local v mm maj min
  v="$(git --version 2>/dev/null | awk '{ print $3 }')"
  mm="$(git_version)" || { bad "git version unknown ($(git --version 2>/dev/null || echo 'no git')): a run stops on it"; hint "$(install_hint git)"; return; }
  read -r maj min <<< "$mm"
  if ! git_min_ok; then
    bad "git $v is older than 2.43: it ignores attr.tree, so git may run a filter from your git config that the agent's .gitattributes names (and 2.38 is the least for safe.bareRepository)"
    hint "$(install_hint git)$([ "$(uname -s)" != Darwin ] || echo ', then open a new terminal (git --version)')"
  elif [ "$min" -lt 45 ] && [ "$maj" = 2 ]; then
    warn "git $v works; 2.45 or later is recommended (INSTALL.md, Your own git)"; hint "$(install_hint git)"
  else good "git $v"; fi
}

# doctor_sandboxed: this terminal is an agent's sandbox (Codex's workspace-write, for one): the
# runner's socket is there but refuses with "permission denied". There the keychain also reads as
# empty and GitHub is unreachable, so the other checks would report a missing token and a stopped VM.
doctor_sandboxed() {
  local sock="$HOME/.colima/ticket-to-pr/docker.sock" err
  [ -z "${DOCKER_HOST:-}" ] && [ -e "$sock" ] || return 1
  err="$(docker -H "unix://$sock" info 2>&1 >/dev/null)" && return 1
  grep -qi 'permission denied' <<< "$err"
}

# doctor_docker: docker answers (the runner's VM starts itself on a run, so a stopped VM only warns).
doctor_docker() {
  local vm="$HOME/.colima/ticket-to-pr"
  if [ -z "${DOCKER_HOST:-}" ] && [ -f "$vm/colima.yaml" ]; then
    if docker -H "unix://$vm/docker.sock" info >/dev/null 2>&1; then
      export DOCKER_HOST="unix://$vm/docker.sock"; good "runner VM is running (colima ticket-to-pr)"
    else
      warn "runner VM is stopped: the next run starts it (about a minute)"; hint "colima start ticket-to-pr"; return 1
    fi
  elif docker info >/dev/null 2>&1; then good "docker answers"
  else bad "docker is not reachable$([ "$(uname -s)" != Darwin ] || echo " and there is no runner VM")"; hint "$(docker_hint)"; return 1
  fi
}

# doctor_shares: docker's VM shares the run folders and the kit's proxies (else a run stops), and on a Mac
# not much more. A kit file outside local/egress stands for "more".
doctor_shares() {
  local mark missing=""
  if [ -d "$TP_HOME" ] && mark="$(mktemp "$TP_HOME/.mount-check.XXXXXX" 2>/dev/null)"; then
    docker_sees "$mark" || { [ $? != 1 ] || missing="$TP_HOME"; }
    rm -f "$mark"
  fi
  if [ "${EGRESS:-on}" = on ]; then
    docker_sees "$HERE/egress/egress.py" || { [ $? != 1 ] || missing="${missing:+$missing and }$HERE/egress"; }
  fi
  if [ -n "$missing" ]; then bad "docker does not share $missing with containers: a run stops"; hint "$(shares_hint)"; return 0; fi
  [ "$(uname -s)" = Darwin ] && docker_sees "${HERE%/local}/install.sh" || return 0
  warn "docker shares more of this Mac with containers than the two folders a run needs (often your whole home)"
  case "${DOCKER_HOST:-}" in
    *"/.colima/ticket-to-pr/"*) hint "limit the runner's VM: local/README.md, What the VM sees" ;;
    *) hint "$(shares_hint)" ;;
  esac
}

# doctor_compose <repo or empty>: docker compose, which starts a repo's .ticket-to-pr/compose.yml
# services: a blocker when the repo has one, else a warning.
doctor_compose() {
  local v
  if v="$(docker compose version --short 2>/dev/null)"; then good "docker compose ${v:-installed}"; return 0; fi
  if [ -n "$1" ] && { [ -f "$1/.ticket-to-pr/compose.yml" ] || git -C "$1" cat-file -e HEAD:.ticket-to-pr/compose.yml 2>/dev/null; }; then
    bad "docker compose does not run (docker compose version): the services in this repo's .ticket-to-pr/compose.yml cannot start"
  else warn "docker compose does not run (docker compose version): a repo with .ticket-to-pr/compose.yml needs it"; fi
  hint "$(compose_hint)"
}

# compose_hint: the fix for a docker with no compose. Homebrew's docker-compose is a plugin that
# docker finds only where ~/.docker/config.json names Homebrew's plugin folder.
compose_hint() {
  if [ "$(uname -s)" != Darwin ]; then printf "install the Docker Compose plugin with your system's package manager (docker-compose-plugin)"; return; fi
  local pre; pre="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
  [ -x "$pre/lib/docker/cli-plugins/docker-compose" ] || printf 'brew install docker-compose, then '
  printf 'add "cliPluginsExtraDirs": ["%s/lib/docker/cli-plugins"] to ~/.docker/config.json' "$pre"
}

# doctor_cores <box memory> <the VM's cores, or empty>: TP_BOX_CPUS itself, then the box's cores (it, else the VM's) against its memory.
doctor_cores() {
  local want="$1" cpus="$2" gb n msg
  if [ -n "${BOX_CPUS:-}" ] && ! msg="$(cpus_error "$BOX_CPUS" "$cpus")"; then bad "$msg"; return 0; fi
  # Build tools start a job per core: the box's memory that was enough on fewer cores may not be.
  gb="$(mem_bytes "$want")" || return 0
  gb=$(( (gb + 1073741823) / 1073741824 ))
  case "$cpus" in ''|*[!0-9]*) return 0 ;; esac
  n="${BOX_CPUS:-$cpus}"
  if [ "$gb" -gt 0 ] && [ "$n" -gt $(( gb * 2 )) ] 2>/dev/null; then
    warn "docker: $n cores for a box of $want${BOX_CPUS:+ (TP_BOX_CPUS; the VM has $cpus)}: a build that starts one job per core may run out of memory; raise TP_BOX_MEMORY (about 1 GB for each 2 cores) or $([ -n "${BOX_CPUS:-}" ] && echo lower || echo set) TP_BOX_CPUS"
  fi
}

# doctor_host <repo or empty> <docker up 1|0>: the bash running this, Docker's runtime and memory
# against what a box needs (repo_memory, local/lib/box.sh), and the disk the run folders take.
doctor_host() {
  local os name mem ver cpus="" rt want="${BOX_MEMORY:-3g}" m need have n=0 kb=0
  good "bash $BASH_VERSION ($BASH)"
  if [ -n "$1" ] && m="$(legacy_memory "$1")" && [ -n "$m" ]; then
    want="$m"; warn "box memory $m comes from .ticket-to-pr/memory: move it to .ticket-to-pr/config as TP_BOX_MEMORY=$m"
  fi
  if [ "${2:-1}" = 1 ]; then
    IFS='|' read -r os name mem ver cpus <<< "$(docker info --format '{{.OperatingSystem}}|{{.Name}}|{{.MemTotal}}|{{.ServerVersion}}|{{.NCPU}}' 2>/dev/null)"
    case "$os|$name|${DOCKER_HOST:-}" in
      *"Docker Desktop"*) rt="Docker Desktop" ;;
      *colima*) rt="Colima" ;;
      *) if [ "$(uname)" = Linux ]; then rt="native (Linux)"; else rt="${os:-unknown}"; fi ;;
    esac
    case "$mem" in ''|*[!0-9]*) mem=0 ;; esac
    have=$(( (mem + 536870912) / 1073741824 ))   # rounded, as repo_memory does
    case "$want" in [1-9]g|[1-9][0-9]g) need=$(( ${want%g} + 1 )) ;; *) need=0 ;; esac   # a size repo_memory cannot read: no compare
    if [ "$have" -ge "$need" ]; then
      good "docker: $rt${ver:+ $ver}, $have GB of memory (a box takes $want, plus 1 GB for the repo's services)"
    else
      case "${DOCKER_HOST:-}" in
        *"/.colima/ticket-to-pr/"*) warn "docker: $rt, $have GB of memory; a box takes $want plus 1 GB: the next run restarts the runner's VM with $need GB (about a minute)" ;;
        *) bad "docker: $rt, $have GB of memory; a run needs $need GB (a box takes $want, plus 1 GB for the repo's services)"
           case "$rt" in
             "Docker Desktop") hint "Docker Desktop > Settings > Resources > Memory: $need GB or more, or set TP_BOX_MEMORY lower" ;;
             Colima) hint "colima stop && colima start --memory $need, or set TP_BOX_MEMORY lower" ;;
             *) hint "set TP_BOX_MEMORY lower than $want (your shell or .ticket-to-pr/config)" ;;
           esac ;;
      esac
    fi
  fi
  doctor_cores "$want" "$cpus"
  # A run never removes its own folder, and each holds a full clone of the repo.
  if [ -d "$TP_HOME/runs" ]; then
    n="$(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
    kb="$(du -sk "$TP_HOME/runs" 2>/dev/null | awk '{ print $1 }')"
  fi
  good "run folders: $n in $TP_HOME/runs, $(( ${kb:-0} / 1024 )) MB"
  hint "each run keeps its folder, a full clone of the repo, until ticket-to-pr clean removes those older than 14 days (--older-than 3d for sooner)"
}

# doctor_image: the box image, and the extra root certificates it should trust. Read-only: the
# Zscaler export that ca_dir does on a run is only reported here.
doctor_image() {
  local d="${TP_CA_DIR:-$TP_HOME/ca}" id have
  if [ ! -d "$d" ] && command -v security >/dev/null 2>&1 \
     && [ -n "$(security find-certificate -a -c "Zscaler Root CA" -p 2>/dev/null)" ]; then
    warn "Zscaler root certificate in the keychain: the next run exports it to $d and rebuilds the image"
  elif [ "$(ca_id "$d")" != none ]; then
    good "extra root certificates: $(find "$d" -maxdepth 1 -name '*.crt' | wc -l | tr -d ' ') in $d"
  fi
  [ "${1:-1}" = 1 ] || return 0   # docker is down: the image cannot be read
  id="$(ca_id "$d")"
  # Docker 29 prints an empty line before a missing image's error: no newline in the answer.
  have="$( { docker image inspect -f '{{ index .Config.Labels "ticket-to-pr.ca" }}' "$IMAGE" 2>/dev/null || echo missing; } | tr -d '\n')"
  [ "$have" != "<no value>" ] && [ -n "$have" ] || have=none
  if [ "$have" = missing ]; then warn "image $IMAGE is not built: the next run builds it (a few minutes)"
  elif [ "$have" != "$id" ]; then warn "image $IMAGE trusts other certificates than $d: the next run rebuilds it"
  else good "image $IMAGE is built"; fi
}

# doctor_agent <name>: the agent's sign-in, as a run checks it.
doctor_agent() {
  local msg
  if msg="$( (export TP_CHECK_ONLY=1; load_agent "$1" && agent_check) 2>&1 )"; then
    good "agent $1 is signed in${TP_MODEL:+ (model $TP_MODEL)}$([ "${CFG_SRC_TP_AGENT:-default}" = default ] || echo ", from $CFG_SRC_TP_AGENT")"
  else
    bad "agent $1 is not ready: ${msg#error: }"
  fi
}

# doctor_review: the cross-model reviewer's settings and sign-in, as a run checks them; nothing when none is set.
doctor_review() {
  local msg
  [ -n "${REVIEW_AGENT:-}" ] || return 0
  if msg="$( (export TP_CHECK_ONLY=1; review_check) 2>&1 )"; then
    good "reviewer $REVIEW_AGENT is signed in${TP_REVIEW_MODEL:+ (model $TP_REVIEW_MODEL)}"
  else
    bad "reviewer $REVIEW_AGENT is not ready: $(printf '%s' "$msg" | sed 's/^error: //' | paste -sd' ' -)"
  fi
}

# lint_targets <repo>: the Makefile's targets whose name says they lint, as "a, b".
lint_targets() {
  local mk
  for mk in GNUmakefile makefile Makefile; do [ -f "$1/$mk" ] && break; done
  [ -f "$1/$mk" ] || return 0
  sed -nE 's/^([A-Za-z0-9_.-]*(lint|vet|staticcheck|golangci)[A-Za-z0-9_.-]*):.*/\1/p' "$1/$mk" | sort -u | paste -sd, - | sed 's/,/, /g'
}

# lint_scripts <repo>: the repo's lint scripts (*lint*.sh at the top or in scripts/), as "a, b".
lint_scripts() {
  { find "$1" "$1/scripts" -maxdepth 1 -name '*lint*.sh' 2>/dev/null || true; } | sed "s#^$1/##" | sort -u | paste -sd, - | sed 's/,/, /g'
}

# doctor_repo <repo>: the kit for this repo (local, or committed on the default branch) and its gate.
doctor_repo() {
  local repo="$1" default base missing kit gate_src=""
  # Without origin/HEAD (a remote added by hand, not cloned) each run asks origin (base_branch).
  if git -C "$repo" remote get-url origin >/dev/null 2>&1 && ! git -C "$repo" symbolic-ref -q refs/remotes/origin/HEAD >/dev/null 2>&1; then
    warn "origin/HEAD is not set: each run asks origin for its default branch ($(base_branch "$repo" 2>/dev/null))"; hint "git remote set-head origin -a"
  fi
  kit="$(repo_kit "$repo")" || true
  if [ -n "$kit" ]; then
    missing="$(kit_missing "$kit" | paste -sd, - | sed 's/,/, /g')"
    if [ -z "$missing" ]; then good "local kit in $([ "$kit" = "$repo/$LOCAL_KIT" ] && echo "$LOCAL_KIT" || echo "$kit, the main checkout's") (not committed; tickets' PRs carry only the change)"; gate_src="$kit/scripts/check.sh"
    else bad "the local kit lacks $missing"; hint "ticket-to-pr update"; fi
    if ! git -C "$repo" check-ignore -q "$LOCAL_KIT/AGENTS.md"; then
      bad "$LOCAL_KIT is not ignored: git could commit it"; hint "echo /.ticket-to-pr/ >> .git/info/exclude"
    fi
    if [ -d "$repo/backlog" ] && [ -z "$(git -C "$repo" ls-files -- backlog)" ] && ! git -C "$repo" check-ignore -q backlog/x.md; then
      warn "backlog/ is not ignored: your tickets show in git status"; hint "echo /backlog/ >> .git/info/exclude"
    fi
  else
    # The committed kit: on origin's default branch, where tickets start.
    default="$(base_branch "$repo")"
    if git -C "$repo" remote get-url origin >/dev/null 2>&1; then
      git -C "$repo" fetch -q origin 2>/dev/null || warn "could not fetch origin: checking the last fetched state"
      base="origin/$default"
    else base="$default"; fi
    if ! git -C "$repo" rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1; then
      bad "no branch $base: tickets start there"; hint "push it"; return
    fi
    missing="$(base_missing "$repo" "$base" 2>/dev/null | paste -sd, - | sed 's/,/, /g')"
    if [ -z "$missing" ]; then good "the install is merged on $default"; gate_src="git:$base"
    elif [ -x "$repo/scripts/check.sh" ]; then
      bad "$default lacks the kit's files ($missing): a run stops there"; hint "commit the install, open a PR, merge it into $default"
      gate_src="$repo/scripts/check.sh"
    else
      bad "no kit for this repo"; hint "bash ${HERE%/local}/get.sh --local (a local kit: nothing is committed)"; return
    fi
  fi
  doctor_kit_files
  if [ -f "$repo/CLAUDE.md" ] && ! [ "$repo/CLAUDE.md" -ef "$repo/AGENTS.md" ] && ! grep -qE '(^|[[:space:]])@(\./)?AGENTS\.md' "$repo/CLAUDE.md"; then
    warn "CLAUDE.md does not bring in AGENTS.md: Claude Code run by hand never reads it"; hint "add a line @AGENTS.md to CLAUDE.md"
  fi
  # A committed gate reaches tickets once merged: the default branch's is the one they get.
  if [ "${gate_src#git:}" != "$gate_src" ] && [ -f "$repo/scripts/check.sh" ] \
     && ! git -C "$repo" show "${gate_src#git:}:scripts/check.sh" 2>/dev/null | cmp -s - "$repo/scripts/check.sh"; then
    warn "scripts/check.sh on $default differs from this checkout's: tickets get $default's"; hint "commit this checkout's gate on a branch, open a PR, merge it"
  fi
  doctor_services "$repo" "$kit"
  doctor_gate_lint
}

# doctor_kit_files: the kit's files in the repo against this kit version (doctor_repo's locals).
doctor_kit_files() {
  local out
  out="$("${HERE%/local}/install.sh" --update --check "$repo" 2>&1 | term_text)" || true   # exits 1 when stale
  if printf '%s\n' "$out" | grep -qE '^(missing|stale) '; then
    warn "kit files are out of date: $(printf '%s\n' "$out" | grep -E '^(missing|stale) ' | awk '{ f = ($2 == ".gitignore" || $2 == "exclude") ? "ignore lines" : $2; if (!seen[f]++) print f }' | paste -sd, - | sed 's/,/, /g')"
    # An unedited gate from an older kit: tickets are judged by it until update replaces it.
    printf '%s\n' "$out" | sed -n 's/^stale     scripts\/check\.sh (\(.*\))$/\1/p' | while IFS= read -r l; do
      warn "stale scripts/check.sh ($l): tickets are judged by the older gate; it is unedited, so update replaces it"
    done
    hint "ticket-to-pr update$([ -n "$kit" ] || echo ', then commit on a branch and open a PR')"
  else good "kit files are current"; fi
  # An edited gate: update leaves it, so it misses the kit's later gate fixes.
  printf '%s\n' "$out" | sed -n 's/^edited    scripts\/check\.sh (\(.*\))$/\1/p' | while IFS= read -r l; do
    warn "scripts/check.sh is ${l%%: update leaves it*}: update leaves it"; [ "${l#*; see what}" = "$l" ] || hint "see what${l#*; see what}"
  done
  # Workflows an older kit wrote and you edited, which lack what the kit's now have.
  printf '%s\n' "$out" | sed -n 's/^old       //p' | while IFS= read -r l; do warn "$l"; done
  # Why an unedited file from an older kit may read as edited: update cannot see the kit's history.
  # Said only beside a file update could not match (edited, old), not after one it matched.
  if printf '%s\n' "$out" | grep -qE '^(edited    scripts/check\.sh|old       )'; then
    printf '%s\n' "$out" | sed -n 's/^ *(\(this kit is .*\))$/\1/p' | head -1 | while IFS= read -r l; do warn "$l"; done
  fi
}

# doctor_gate_lint: whether the gate tickets get (gate_src: doctor_repo's) lints.
doctor_gate_lint() {
  local gt
  case "$gate_src" in
    '') return 0 ;;
    git:*) gt="$(git -C "$repo" show "${gate_src#git:}:scripts/check.sh" 2>/dev/null)" ;;
    *) gt="$(cat "$gate_src")" ;;
  esac
  gt="$(printf '%s\n' "$gt" | sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p' | head -1)"
  case "$gt" in *[!A-Za-z0-9_./\ -]*)   # not what install.sh writes (gate_state): not echoed
    warn "the gate's MAKE_TARGETS holds characters other than target names: read it in scripts/check.sh"; return 0 ;; esac
  if [ -n "$gt" ]; then
    case " $gt " in
      *" check "*|*" lint "*) good "gate runs make $gt" ;;
      *) local lt ls; lt="$(lint_targets "$repo")"; ls="$(lint_scripts "$repo")"; [ -n "$lt" ] || lt="the repo's lint target"
         warn "gate runs make $gt: nothing in it lints"
         hint "add $lt to MAKE_TARGETS in $([ -n "$kit" ] && echo "$LOCAL_KIT/")scripts/check.sh"
         [ -z "$ls" ] || hint "the repo has $ls: a Makefile target that runs it can go there too" ;;
    esac
  else
    good "gate: scripts/check.sh"
  fi
}

# push_trigger [event]: reads one workflow file on stdin and prints "all" when a push to a ticket's
# branch (ticket/...) runs it, "create" when only on: create does (the push creates the branch),
# "unclear" when this simple line reading cannot tell (no on: found, a flow list or mapping split over
# lines), else "clear". Branch filter patterns as GitHub reads them: ** anything, * no slash, ? one
# character, ! negates. With event workflow_run: the same for a run on a ticket's branch (its
# branches: filter is read like push's).
push_trigger() {
  awk -v ev="${1:-push}" '
    BEGIN { q = sprintf("%c", 39) }
    function ind(s) { match(s, /^ */); return RLENGTH }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function unq(s) { s = trim(s); if (s ~ /^".*"$/ || s ~ ("^" q ".*" q "$")) s = substr(s, 2, length(s) - 2); return s }
    function hits(p,   r) {
      r = p; gsub(/\./, "\\.", r); gsub(/\*\*/, "~~", r); gsub(/\*/, "[^/]*", r); gsub(/~~/, ".*", r); gsub(/\?/, ".", r)
      return ("ticket/t-001-x-claude-1" ~ ("^" r "$"))
    }
    function add(key, v,   i, n, parts) {
      v = trim(v); if (v == "") return
      if (v ~ /^\[/ && v !~ /\]$/) { unclear = 1; return }   # a flow list split over lines
      if (v ~ /^\[/) { gsub(/^\[|\]$/, "", v); n = split(v, parts, ","); for (i = 1; i <= n; i++) if (unq(parts[i]) != "") pat[key, ++np[key]] = unq(parts[i]); return }
      pat[key, ++np[key]] = unq(v)
    }
    { line = $0; sub(/\r$/, "", line)
      if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) next
      sub(/[ \t]+#.*$/, "", line) }
    inon && evi <= 0 && line ~ /^-[ \t]/ { k = unq(substr(line, 3)); if (k == ev) haspush = 2; if (k == "create") create = 1; next }   # on: as a list at column 0
    # The top-level on: key.
    ind(line) == 0 {
      inon = 0; inpush = 0
      if (line ~ ("^(\"on\"|" q "on" q "|on|true)[ \t]*:")) {
        found = 1; v = line; sub(/^[^:]*:/, "", v); v = trim(v)
        if (v == "") { inon = 1; evi = -1; next }
        if (v ~ /^[\[{]/ && v !~ /[\]}]$/) { state = "unclear"; next }   # split over lines
        if (v ~ /^\[/) { gsub(/[\[\]"]/, " ", v); gsub(q, " ", v); v = " " v " "; state = (v ~ ("[ ,]" ev "[ ,]")) ? "all" : (v ~ /[ ,]create[ ,]/) ? "create" : "clear"; next }
        if (v ~ /^\{/) { state = (v ~ (ev "|create")) ? "unclear" : "clear"; next }
        state = (unq(v) == ev) ? "all" : (unq(v) == "create") ? "create" : "clear"; next
      }
      next
    }
    inon {
      i = ind(line); t = trim(line)
      if (evi < 0) evi = i
      if (i == evi) {   # an event
        inpush = 0
        if (t ~ /^- /) { k = unq(substr(t, 3)); if (k == ev) haspush = 2; if (k == "create") create = 1; next }   # on: as a list
        k = t; sub(/[ \t]*:.*$/, "", k)
        if (unq(k) == "create" && t ~ /:/) create = 1   # create takes no filter: any new branch
        if (unq(k) == ev && t ~ /:/) {
          v = t; sub(/^[^:]*:/, "", v); v = trim(v); haspush = 1
          if (v == "") { inpush = 1; pki = -1; cur = "" }
          else if (v ~ /^(\{\}|null|~)$/) haspush = 2
          else unclear = 1
        }
        next
      }
      if (!inpush) next
      if (pki < 0) pki = i
      if (cur ~ /^(branches|branches-ignore)$/ && t ~ /^- /) { add(cur, substr(t, 3)); next }
      if (i == pki) {
        key = t; sub(/[ \t]*:.*$/, "", key); key = unq(key); v = t; sub(/^[^:]*:/, "", v); cur = key
        if (key ~ /^(branches|branches-ignore|tags|tags-ignore)$/) { has[key] = 1; add(key, v) }
        next
      }
    }
    END {
      if (state != "") { print state; exit }
      if (!found) { print "unclear"; exit }   # GitHub needs on:, so one this reading missed
      if (!haspush) { print (create ? "create" : "clear"); exit }
      if (unclear) { print "unclear"; exit }
      if (haspush == 2) { print "all"; exit }   # push: with nothing under it, or on: as a list naming push
      if (has["branches"]) {
        inc = 0; for (k = 1; k <= np["branches"]; k++) { p = pat["branches", k]; if (p ~ /^!/) { if (hits(substr(p, 2))) inc = 0 } else if (hits(p)) inc = 1 }
        print (inc ? "all" : create ? "create" : "clear"); exit
      }
      if (has["branches-ignore"]) {
        ex = 0; for (k = 1; k <= np["branches-ignore"]; k++) if (hits(pat["branches-ignore", k])) ex = 1
        print (!ex ? "all" : create ? "create" : "clear"); exit
      }
      if (has["tags"] || has["tags-ignore"]) { print (create ? "create" : "clear"); exit }   # tags only: no branch push runs it
      print "all"
    }
  '
}

# pr_trigger: reads one workflow file on stdin and prints pull_request and pull_request_target, one a
# line, for each of them that a draft PR's events run: each unless its types: are only closed or
# ready_for_review (a person marks a draft ready). A flow mapping is read as running on drafts. The
# name is followed by " ready" when its types take ready_for_review (with none given, they do not).
pr_trigger() {
  awk '
    BEGIN { q = sprintf("%c", 39) }
    function ind(s) { match(s, /^ */); return RLENGTH }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function unq(s) { s = trim(s); if (s ~ /^".*"$/ || s ~ ("^" q ".*" q "$")) s = substr(s, 2, length(s) - 2); return s }
    function ev(e) { return e == "pull_request" || e == "pull_request_target" }
    function words(v, e,   n, i, w) { gsub(/[\[\]{}:,"]/, " ", v); gsub(q, " ", v); n = split(v, w, " "); for (i = 1; i <= n; i++) if (e == "") { if (ev(w[i])) on[w[i]] = 1; if (w[i] == "ready_for_review") flowready = 1 } else typ[e, w[i]] = 1 }
    { line = $0; sub(/\r$/, "", line)
      if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) next
      sub(/[ \t]+#.*$/, "", line) }
    inon && evi <= 0 && line ~ /^-[ \t]/ { e = unq(substr(line, 3)); if (ev(e)) on[e] = 1; next }   # on: as a list at column 0
    ind(line) == 0 {
      inon = 0; cur = ""
      if (line ~ ("^(\"on\"|" q "on" q "|on|true)[ \t]*:")) { v = line; sub(/^[^:]*:/, "", v); v = trim(v); if (v == "") { inon = 1; evi = -1 } else words(v, "") }
      next
    }
    inon {
      i = ind(line); t = trim(line)
      if (evi < 0) evi = i
      if (i == evi) {
        cur = ""
        if (t ~ /^- /) { if (ev(unq(substr(t, 3)))) on[unq(substr(t, 3))] = 1; next }
        k = t; sub(/[ \t]*:.*$/, "", k); k = unq(k)
        if (ev(k)) { on[k] = 1; v = t; sub(/^[^:]*:/, "", v); if (trim(v) == "") { cur = k; ki = -1 } }
        next
      }
      if (cur == "") next
      if (ki < 0) ki = i
      if (intypes && t ~ /^- /) { words(substr(t, 3), cur); next }   # a block list, at the key indent or deeper
      if (i == ki) { intypes = (t ~ /^types[ \t]*:/); if (intypes) { v = t; sub(/^[^:]*:/, "", v); hast[cur] = 1; words(v, cur) } }
    }
    END {
      for (e in on) {
        rdy = flowready
        if (hast[e]) {
          other = 0; rdy = 0
          for (k in typ) { split(k, kk, SUBSEP); if (kk[1] != e) continue; if (kk[2] == "ready_for_review") rdy = 1; else if (kk[2] != "closed") other = 1 }
          if (!other) continue
        }
        print e (rdy ? " ready" : "")
      }
    }
  '
}

# What names the change's head in a job that runs in the base branch's context: a PR's head
# (pull_request_target, issue_comment) or a finished run's (workflow_run).
WF_HEAD_RE='pull_request[.]head[.](sha|ref)|github[.]head_ref|refs/pull/|gh pr checkout|workflow_run[.](head_sha|head_branch|head_commit|pull_requests)'
# job_holds: reads one workflow file on stdin and prints, for each job under jobs:, "<hold> <quiet>
# <head> <art> <job>". hold is held when its if: mentions draft, or it needs a held job and its if: has
# no always(), failure() or cancelled() (a skipped need skips it), else open. quiet is 1 when it holds no
# secrets (in the job, or outside jobs: as a workflow-level env:; GITHUB_TOKEN, which every job has,
# aside) and runs nothing of the change's: no run:, no local action, no called workflow, and, once it
# checks out code or downloads an artifact, no action but actions/checkout, setup-* (not
# setup-python with pip-install, which can install the change), cache, upload-artifact,
# download-artifact and the kit's secret scan, trufflehog (they read or store files, and run none of them). head is 1 when it checks out a
# head (WF_HEAD_RE on a ref: line, a git fetch/checkout line or gh pr checkout), m when it mentions
# one elsewhere (or a head sha or ref, as HEAD_SHA or pr.head.ref) and checks out a computed ref
# (${{ }} or $VAR: what the head went into?), else 0.
# art is 1 when it takes a workflow_run's artifacts (workflow_run.id, and an artifact download) and
# holds secrets or runs code. Prints only
# "unclear" when this line reading cannot follow the jobs (no jobs:, a flow mapping, an anchor or merge
# key, a needs: list split over lines).
job_holds() {
  awk -v hre="$WF_HEAD_RE" '
    BEGIN { q = sprintf("%c", 39); inert = "^(actions/(checkout|setup-[a-z0-9-]+|cache(/restore|/save)?|upload-artifact|download-artifact)|trufflesecurity/trufflehog)(@|$)"; la = "uses[ \t]*:[ \t]*[\"" q "]?[.]/"; gitco = "(^|[^A-Za-z0-9_./-])git[ \t][^|;&]*(fetch|checkout|switch|pull|clone)"; setpy = "^actions/setup-python(@|$)"; pipi = "(^|[{,][ \t]*|- )[\"" q "]?pip-install[\"" q "]?[ \t]*:" }
    function ind(s) { match(s, /^ */); return RLENGTH }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function unq(s) { s = trim(s); if (s ~ /^".*"$/ || s ~ ("^" q ".*" q "$")) s = substr(s, 2, length(s) - 2); return s }
    function secret(s) { gsub(/secrets[.]GITHUB_TOKEN/, "", s); return s ~ /secrets/ }
    function addneeds(v,   n, i, w) {
      v = trim(v); if (v ~ /^\[/ && v !~ /\]$/) { bad = 1; return }
      gsub(/[\[\],"]/, " ", v); gsub(q, " ", v); n = split(v, w, " "); for (i = 1; i <= n; i++) needs[cj] = needs[cj] " " w[i]
    }
    { line = $0; sub(/\r$/, "", line)
      if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) next
      sub(/[ \t]+#.*$/, "", line) }
    ind(line) == 0 {
      injobs = 0; k = line; sub(/[ \t]*:.*$/, "", k)
      if (unq(k) == "jobs" && line ~ /:/) {
        found = 1; v = line; sub(/^[^:]*:/, "", v); v = trim(v)
        if (v == "") { injobs = 1; ji = -1 } else if (v != "{}") bad = 1   # {}: no jobs
      }
      if (injobs) next
    }
    !injobs { if (line ~ /secrets([^:A-Za-z_]|$)/ && secret(line)) wsec = 1; next }   # not workflow_call: secrets:
    {
      i = ind(line); t = trim(line)
      if (ji < 0) ji = i
      if (i <= ji) {   # a job: its id, then a block mapping
        k = t; sub(/[ \t]*:.*$/, "", k); v = t; sub(/^[^:]*:/, "", v)
        if (i < ji || t ~ /^-/ || t !~ /:/ || trim(v) != "") { bad = 1; next }
        cj = unq(k); jobs[++nj] = cj; jki = -1; key = ""; act = ""; next
      }
      if (jki < 0) jki = i
      if (i == jki && t !~ /^-/) {   # a key of the job
        key = t; sub(/[ \t]*:.*$/, "", key); key = unq(key); v = t; sub(/^[^:]*:/, "", v); v = trim(v)
        if (key == "<<") bad = 1
        else if (key == "if") ifv[cj] = v
        else if (key == "needs") addneeds(v)
        else if (key == "uses") code[cj] = 1   # a called workflow
      } else if (key == "if") ifv[cj] = ifv[cj] " " t   # a block or folded if:
      else if (key == "needs" && t ~ /^- /) addneeds(substr(t, 3))
      if (t ~ /^- /) { act = ""; spi = 0 }   # a new step
      if (!(i == jki && key == "uses")) for (r = t; match(r, /(^|[{,][ \t]*|- )uses[ \t]*:[ \t]*[^],} \t]+/); r = substr(r, RSTART + RLENGTH)) {
        a = substr(r, RSTART, RLENGTH); sub(/^.*uses[ \t]*:/, "", a); a = unq(a); act = a   # a step action
        if (a ~ /^actions\/(checkout|download-artifact)(@|$)/) has[cj] = 1
        if (a !~ inert || (spi && a ~ setpy)) other[cj] = 1
      }
      # setup-python installs what pip-install names (-e . builds the change): not inert then.
      if (tolower(t) ~ pipi) { spi = 1; if (act ~ setpy) other[cj] = 1 }
      if (secret(t)) sec[cj] = 1
      if (t ~ /(^|[^A-Za-z0-9_-])run[ \t]*:/ || t ~ la) code[cj] = 1
      rf = (t ~ /(^|- |[{,][ \t]*)ref[ \t]*:/ && act ~ /^(actions\/checkout(@|$)|$)/)   # a checkout ref:, not another action input
      if (t ~ hre) { if (rf || t ~ gitco || t ~ /gh pr checkout/) head[cj] = 1; else hm[cj] = 1 }
      else if (t ~ /[Hh][Ee][Aa][Dd][._-]?([Ss][Hh][Aa]|[Rr][Ee][Ff])/) hm[cj] = 1   # HEAD_SHA, pr.head.ref
      if ((rf && t ~ /[$][{][{]/ && t !~ /default_branch|base_ref|base[.](sha|ref)/) || (t ~ gitco && t ~ /[$]/)) co[cj] = 1   # a checkout of a computed ref
      if (t ~ /workflow_run[.]id/) wid[cj] = 1
      if (t ~ /[Aa]rtifact|gh run download/) dl[cj] = 1
    }
    END {
      if (bad || !found) { print "unclear"; exit }
      for (n = 1; n <= nj; n++) if (ifv[jobs[n]] ~ /draft/) held[jobs[n]] = 1
      for (more = 1; more; ) {   # needs of held jobs, until nothing changes
        more = 0
        for (n = 1; n <= nj; n++) {
          j = jobs[n]; if (held[j] || ifv[j] ~ /always[(]|failure[(]|cancelled[(]/) continue
          c = split(needs[j], w, " "); for (m = 1; m <= c; m++) if (held[w[m]]) { held[j] = 1; more = 1; break }
        }
      }
      for (n = 1; n <= nj; n++) {
        j = jobs[n]; id = j; gsub(/[^A-Za-z0-9_.-]/, "?", id); s = sec[j] || wsec
        print (held[j] ? "held" : "open"), ((s || code[j] || (has[j] && other[j])) ? 0 : 1), (head[j] ? 1 : (hm[j] && co[j]) ? "m" : 0), ((wid[j] && dl[j] && (s || code[j])) ? 1 : 0), id
      }
    }
  '
}

# push_workflows <repo> <rev>: the workflows at <rev> that run a ticket's code before a person has read
# it, "<how> [<jobs>] <path>" a line: how is all (a push to any branch runs it), create (on: create),
# unclear (a push trigger this simple reading does not follow, or an empty or unreadable file), pr (on:
# pull_request, and jobs, comma-separated, have no draft check and hold secrets or run the change's
# code), prt-head (on: pull_request_target, and jobs with no draft check check out the PR's head),
# wr-head (on: workflow_run, its branches let a ticket's through, and jobs check out the run's head: a
# draft check cannot hold these, the event has no PR), wr-art (the same, and jobs take the run's
# artifacts with secrets or code), ic-head (on: issue_comment, and jobs check out a PR's head),
# head-maybe <event> (jobs mention the head and check something out: by hand), noready (a draft check,
# but pull_request or pull_request_target types without ready_for_review: marking it ready runs
# nothing), jobs-unclear (a PR event, and jobs: this reading cannot follow). The draft check is read
# loosely: a job's if: mentions draft, as the kit's own workflows' do, or the job needs one that does.
push_workflows() {
  local f how body jobs held said
  # -z: a name with non-ASCII or odd characters comes as it is, not quoted (then unreadable).
  git -C "$1" ls-tree -z --name-only "$2" -- .github/workflows/ 2>/dev/null | while IFS= read -r -d '' f; do
    case "$f" in *.yml|*.yaml) ;; *) continue ;; esac
    body="$(git -C "$1" show "$2:$f" 2>/dev/null)" || body=""
    f="${f//$'\n'/?}"   # one line each
    if [ -z "$body" ]; then echo "unclear $f"; continue; fi
    how="$(printf '%s\n' "$body" | push_trigger)" || how=unclear
    case "$how" in all|create|unclear) echo "$how $f" ;; esac
    jobs="$(printf '%s\n' "$body" | job_holds)"
    held=""; ! grep -q '^held ' <<<"$jobs" || held=1
    said=""
    wf_pr_triggers
    wf_comment_triggers
  done
}

# wf_pr_triggers: push_workflows' lines for one workflow's pull_request and pull_request_target
# triggers (push_workflows' locals: f, body, jobs, held, said).
wf_pr_triggers() {
  local e r ids
  while read -r e r; do
    if [ "$jobs" = unclear ]; then
      # pull_request_target runs the default branch's workflow: the change's code only once checked out.
      if [ -z "$said" ] && { [ "$e" = pull_request ] || grep -qE "$WF_HEAD_RE" <<<"$body"; }; then echo "jobs-unclear $f"; said=1; fi
      continue
    fi
    if [ "$e" = pull_request ]; then ids="$(awk '$1 == "open" && $2 == 0 { print $5 }' <<<"$jobs" | paste -sd, -)"; how="pr"
    else
      ids="$(awk '$1 == "open" && $3 == "m" { print $5 }' <<<"$jobs" | paste -sd, -)"
      [ -z "$ids" ] || echo "head-maybe $e $ids $f"
      ids="$(awk '$1 == "open" && $3 == 1 { print $5 }' <<<"$jobs" | paste -sd, -)"; how="prt-head"
    fi
    [ -z "$ids" ] || echo "$how $ids $f"
    [ -z "$held" ] || [ "$r" = ready ] || echo "noready $e $f"
  done < <(printf '%s\n' "$body" | pr_trigger)
}

# wf_comment_triggers: the same for its workflow_run and issue_comment triggers.
wf_comment_triggers() {
  local e ids
  # workflow_run runs in the default branch's context after the PR's CI, draft or not; issue_comment
  # on any comment, the runner's (posted as you) too.
  for e in workflow_run issue_comment; do
    grep -q "$e" <<<"$body" || continue
    case "$(printf '%s\n' "$body" | push_trigger "$e")" in all|unclear) ;; *) continue ;; esac
    if [ "$jobs" = unclear ]; then
      [ -n "$said" ] || ! grep -qE "$WF_HEAD_RE" <<<"$body" || { echo "jobs-unclear $f"; said=1; }
      continue
    fi
    how=wr; [ "$e" = workflow_run ] || how=ic
    ids="$(awk '$3 == 1 { print $5 }' <<<"$jobs" | paste -sd, -)"
    [ -z "$ids" ] || echo "$how-head $ids $f"
    ids="$(awk '$3 == "m" { print $5 }' <<<"$jobs" | paste -sd, -)"
    [ -z "$ids" ] || echo "head-maybe $e $ids $f"
    [ "$how" = wr ] || continue
    ids="$(awk '$4 == 1 { print $5 }' <<<"$jobs" | paste -sd, -)"
    [ -z "$ids" ] || echo "wr-art $ids $f"
  done
}

# push_warnings <repo>: one line per workflow push_workflows names, on the branch tickets start from.
push_warnings() {
  local rev f how ids js s e
  rev="origin/$(base_branch "$1" 2>/dev/null)"
  git -C "$1" rev-parse -q --verify "$rev^{commit}" >/dev/null 2>&1 || rev=HEAD
  push_workflows "$1" "$rev" | while read -r how f; do
    ids=""; e=""
    case "$how" in head-maybe) e="${f%% *}"; f="${f#* }" ;; esac
    case "$how" in pr|prt-head|wr-head|wr-art|ic-head|head-maybe|noready) ids="${f%% *}"; f="${f#* }" ;; esac
    case "$ids" in *,*) js="jobs ${ids//,/, }" s="" ;; *) js="job $ids" s=s ;; esac   # s: the verb's
    case "$how" in
      all) echo "$f runs on a push to any branch: a ticket's branch runs it, with the repo's secrets, before anyone reads the change (a draft PR holds back only jobs that check for drafts)" ;;
      create) echo "$f runs on: create, so pushing a ticket's new branch runs it, with the repo's secrets, before anyone reads the change: drop create, or have its jobs check if: github.ref_type == 'tag'" ;;
      pr) echo "$f runs on pull_request and its $js, holding secrets or running the change's code, do${s/s/es}n't check for drafts: a ticket's draft PR runs it, with the repo's secrets, before anyone reads the change (a draft holds back only jobs that check for drafts)" ;;
      prt-head) echo "$f runs on pull_request_target and its $js check$s out the PR's head with no draft check: the agent's code runs with the repo's secrets and a token that can write as soon as the draft PR opens" ;;
      wr-head) echo "$f runs on workflow_run and its $js check$s out the run's head: after CI on a ticket's draft PR, the agent's code runs with the repo's secrets and a token that can write (a draft check cannot hold it; filter its branches)" ;;
      wr-art) echo "$f runs on workflow_run and its $js take$s the triggering run's artifacts (workflow_run.id) with secrets or run: steps: a ticket's draft PR's CI made them, so they are the agent's to shape (artifact poisoning); filter its branches" ;;
      ic-head) echo "$f runs on issue_comment and its $js check$s out a PR's head: a comment on a ticket's PR, yours or one the runner posts as you, can start the agent's code with the repo's secrets and a token that can write; check which comments start it (the runner breaks a / at the start of a line it posts, not one mid-line)" ;;
      head-maybe) echo "$f runs on $e and its $js check$s out code and mention$s the head (the PR's or the run's) on another line: check by hand that no checkout there takes the head, the agent's code, with the repo's secrets and a token that can write" ;;
      noready) echo "$f checks for drafts but its $ids types leave out ready_for_review: marking the draft ready starts nothing, so its draft-checked jobs never run on the PR (a required check skipped by if: reads as passed)" ;;
      jobs-unclear) echo "$f runs on a pull request's events and doctor cannot read its jobs: (a flow mapping, an anchor, no jobs:): check by hand that each job holding secrets or running the change's code checks for drafts" ;;
      *) echo "$f: cannot tell which branches its push trigger takes, or the file reads as empty: check that it leaves out ticket/** and checks for drafts" ;;
    esac
  done
}

# The fix for what push_warnings names, said once after its lines (doctor, --gate-only).
PUSH_FIX="under on: push:, add branches: [main] (or branches-ignore: ['ticket/**']); in a pull_request or pull_request_target workflow, give each job if: github.event.pull_request.draft == false and add ready_for_review to the event's types (types: [opened, synchronize, reopened, ready_for_review]); under on: workflow_run:, add branches-ignore: ['ticket/**']; have an issue_comment workflow that checks out a PR's head start only on a command that begins the comment (startsWith), which the runner's comments never do; see docs/github-actions.md, CI and drafts"

# doctor_workflows <repo>: push_warnings, with the fix.
doctor_workflows() {
  local l n=0
  while IFS= read -r l; do warn "$l"; n=$((n + 1)); done < <(push_warnings "$1" | term_text)
  if [ "$n" = 0 ]; then good "no workflow runs a ticket's code before a person reads it (on a push to its branch, or on its draft PR)"
  else hint "$PUSH_FIX"; fi
}

# doctor_network <repo or empty> <agent>: the hosts each phase's box may reach, as a run builds the
# list (local/lib/egress.sh): the repo's from its default branch, yours from $TP_HOME/allow-hosts.
doctor_network() {
  local repo="$1" tmp base agent_list gate_list line
  if [ "$EGRESS" != on ]; then warn "network lock is off (TP_EGRESS=$EGRESS): boxes reach anything"; return 0; fi
  tmp="$(mktemp -d)"
  if [ -n "$repo" ]; then
    base="$(base_branch "$repo")"
    git -C "$repo" rev-parse -q --verify "origin/$base^{commit}" >/dev/null 2>&1 && base="origin/$base"
    git -C "$repo" show "$base:.ticket-to-pr/allow-hosts" > "$tmp/repo" 2>/dev/null && repo_hosts "$tmp/repo" > "$tmp/allow-hosts" 2>"$tmp/dropped"
  fi
  # The agent's hosts come from its agent_prepare, run here on throwaway folders.
  mkdir -p "$tmp/home"
  agent_list="$( (AGENT_OUTSIDE=0; AGENT_RELAY=(); load_agent "$2" && agent_prepare "$tmp/home" "$tmp" && relay_take &&
    if [ "$AGENT_OUTSIDE" = 1 ]; then echo "no lock: it works outside the box, on this machine"
    else egress_list "$tmp/allow-hosts" agent; ! relay_on || echo "and ${AGENT_RELAY[0]} through the login relay, which holds its sign-in"; fi) 2>/dev/null | paste -sd' ' -)"
  gate_list="$(egress_list "$tmp/allow-hosts" gate | paste -sd' ' -)"
  good "network lock: each box reaches only these hosts (port 443 unless an entry names one)"
  hint "agent ($2): ${agent_list:-could not read its hosts}"
  hint "gate: $gate_list"
  [ ! -f "$TP_HOME/allow-hosts" ] || hint "yours, in both: $TP_HOME/allow-hosts"
  [ ! -s "$tmp/dropped" ] || while IFS= read -r line; do warn "$line"; done < "$tmp/dropped"
  rm -rf "$tmp"
}

# secret_hint <NAME>: how to store a sign-in token once on this machine. The runner reads the macOS
# keychain, then the environment; Linux has no keychain it reads, so there it is an env var.
secret_hint() {
  if command -v security >/dev/null 2>&1; then
    printf 'security add-generic-password -s ticket-to-pr -a %s -w' "$1"
  else
    printf "put the line export %s=<token> in ~/.config/ticket-to-pr.env with an editor (not echo: it stays in history), chmod 600 it, and add '. ~/.config/ticket-to-pr.env' to ~/.bashrc" "$1"
  fi
}

# leftovers: what runs that ended without cleaning up left in Docker, "container|network|volume
# <name>" per line: anything named for a run's stamp (tp-[kind-]YYYYMMDD-HHMMSS-... or _...): egress
# proxies, boxes, compose services and their volumes and networks (live.sh's too), internal networks
# (each takes a /16 of Docker's address pools), per-run caches. The shared caches (one per repo,
# tp-cache-<repo>-<hash> and tp-gate-cache-<repo>-<hash>; live.sh's too) are kept. While another run is going (run.sh, live.sh or the eval's scripts), only
# what is stamped before the oldest of them started: anything newer may be its own.
LEFTOVER_RE='^tp-([a-z]+-){0,2}[0-9]{8}-[0-9]{6}[-_]'
leftovers() {
  local since before=""
  since="$(others_since)"
  if [ -n "$since" ]; then
    # Two seconds early: the start time is read in whole seconds, the stamp too.
    before="$(stamp_at $(( $(date +%s) - since - 2 )))" || return 0
  fi
  {
    docker ps -a --format '{{.Names}}' 2>/dev/null | grep -E "$LEFTOVER_RE" | sed 's/^/container /'
    docker network ls --format '{{.Name}}' 2>/dev/null | grep -E "$LEFTOVER_RE" | sed 's/^/network /'
    docker volume ls --format '{{.Name}}' 2>/dev/null | grep -E "$LEFTOVER_RE" | sed 's/^/volume /'
  } | awk -v b="$before" '{ s = $2; sub(/^tp-/, "", s); sub(/^[a-z]+-/, "", s); sub(/^[a-z]+-/, "", s)
                            if (b == "" || substr(s, 1, 15) < b) print }'
  return 0
}

# stamp_at <epoch seconds>: that time as a run's stamp (YYYYMMDD-HHMMSS, local time, as run.sh and
# live.sh write it). GNU date, then BSD's (macOS).
stamp_at() { date -d "@$1" +%Y%m%d-%H%M%S 2>/dev/null || date -r "$1" +%Y%m%d-%H%M%S; }

# others_since: how many seconds ago the oldest ticket-to-pr run other than this one started (run.sh,
# live.sh, the eval's scripts), or nothing when none is going. This run's own subshells, and the
# shell that started it, carry run.sh in their command lines too: a process counts only if it neither
# descends from this one nor is one of its parents.
others_since() {
  ps -A -o pid= -o ppid= -o etime= -o command= 2>/dev/null | awk -v me="$$" '
    { pp[$1] = $2; if ($0 ~ /local\/(run|live)\.sh|eval\/[a-z]+\.sh/) { r[$1] = 1; e[$1] = $3 } }
    END { for (q = me; q > 1; q = pp[q]) up[q] = 1
          for (p in r) { if (p in up) continue; q = p; while (q > 1 && q != me) q = pp[q]; if (q == me) continue
            # etime is [[dd-]hh:]mm:ss
            t = e[p]; d = 0; if (index(t, "-")) { d = substr(t, 1, index(t, "-") - 1); t = substr(t, index(t, "-") + 1) }
            n = split(t, f, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + f[i]; s += d * 86400
            if (s > oldest) oldest = s; found = 1 }
          if (found) print oldest + 0 }'
}

# others_running: a ticket-to-pr run other than this one is going on this machine.
others_running() { [ -n "$(others_since)" ]; }

# clean_leftovers: remove what leftovers lists (for ticket-to-pr clean). While another run is going,
# what it may be using stays.
clean_leftovers() {
  local kind name
  if others_running; then say "a ticket-to-pr run is going: what it may be using stays (anything stamped after it started); clean again after it ends"; fi
  leftovers | while read -r kind name; do   # containers come first, so their networks are free
    case "$kind" in
      container) docker rm -f -v "$name" ;;
      network) docker network rm "$name" ;;
      volume) docker volume rm -f "$name" ;;
    esac >/dev/null 2>&1 || true
  done
  say "removed what earlier runs left in Docker; left: $(leftovers | wc -l | tr -d ' ')"
}

# doctor_leftovers: count them, and say how to remove them.
doctor_leftovers() {
  local l
  ! others_running || good "another ticket-to-pr run is going: what it may be using is not counted"
  l="$(leftovers)"
  if [ -z "$l" ]; then good "no leftovers of earlier runs in Docker"; return 0; fi
  warn "left in Docker by runs that ended without cleaning up: $(printf '%s\n' "$l" | grep -c '^container tp-egress-') egress proxies, $(printf '%s\n' "$l" | grep -c '^container ') containers in all, $(printf '%s\n' "$l" | grep -c '^network ') networks (each a /16 of Docker's address pools: new runs fail when they run out), $(printf '%s\n' "$l" | grep -c '^volume ') volumes"
  hint "ticket-to-pr clean (or by hand: docker rm -f \$(docker ps -aq -f name=tp-egress- -f name=tp-relay-); docker network prune)"
}

# doctor_services <repo> <local kit or empty>: the box's services and environment, and where runs
# read them from: the default branch, else (a local kit) this checkout's copy. --gate-only reads the
# working tree.
doctor_services() {
  local repo="$1" kit="$2" base f rc have=""
  base="$(base_branch "$repo")"; ! git -C "$repo" remote get-url origin >/dev/null 2>&1 || base="origin/$base"
  for f in compose.yml env; do
    if git -C "$repo" cat-file -e "$base:.ticket-to-pr/$f" 2>/dev/null; then
      good ".ticket-to-pr/$f: runs read it from $base"; [ "$f" != compose.yml ] || have=1
      if [ -f "$repo/.ticket-to-pr/$f" ] && ! git -C "$repo" show "$base:.ticket-to-pr/$f" | cmp -s - "$repo/.ticket-to-pr/$f"; then
        warn ".ticket-to-pr/$f here differs from $base: runs ignore your edits until they are merged"
        hint "try them first: ticket-to-pr --gate-only reads the working tree"
      fi
    elif [ -f "$repo/.ticket-to-pr/$f" ] && [ -n "$kit" ]; then
      good ".ticket-to-pr/$f: runs read this checkout's copy"; [ "$f" != compose.yml ] || have=1
    elif [ -f "$repo/.ticket-to-pr/$f" ]; then
      warn ".ticket-to-pr/$f is not on $base: runs ignore it until it is merged"
      hint "try it first: ticket-to-pr --gate-only reads the working tree"
    fi
  done
  [ -z "$have" ] || return 0
  for rc in docker-compose.yml docker-compose.yaml compose.yml compose.yaml; do
    [ -f "$repo/$rc" ] || continue
    warn "$rc is here but the box has no .ticket-to-pr/compose.yml: if the tests need its services, they fail in the box"
    hint "ticket-to-pr --gate-only tells: if it fails, copy the services the tests need into .ticket-to-pr/compose.yml (no secrets, no ports; reached by service name)"
    return 0
  done
}

# doctor <repo or empty> <agent>: every check, then a verdict. Exit 1 when something blocks a run.
doctor() {
  local repo="$1" agent="$2" up=1
  if doctor_sandboxed; then
    bad "this terminal's sandbox blocks ticket-to-pr: from here it cannot reach the runner's VM, the keychain or GitHub"
    hint "run ticket-to-pr outside the sandbox: in Codex, approve the command when asked, or start Codex with --sandbox danger-full-access"
    echo; echo "The other checks are skipped: in the sandbox they would all fail."; return 1
  fi
  doctor_kit
  doctor_command
  doctor_tools
  doctor_git
  if doctor_docker; then doctor_shares; else up=0; fi
  doctor_compose "$repo"
  doctor_image "$up"
  doctor_host "$repo" "$up"
  [ "$up" = 0 ] || doctor_leftovers
  doctor_agent "$agent"
  doctor_review
  if [ -n "$repo" ]; then doctor_repo "$repo"; doctor_workflows "$repo"; else warn "not in a git repo: repo checks skipped (cd into the repo)"; fi
  doctor_network "$repo" "$agent"
  echo
  if [ "$DOC_FAIL" = 0 ]; then
    echo "Ready.$([ -n "$repo" ] && echo " Run a ticket: ticket-to-pr T-001")"
  else
    echo "$DOC_FAIL problem(s) above (❌) stop a run: fix them, then run ticket-to-pr doctor again."
    return 1
  fi
}
