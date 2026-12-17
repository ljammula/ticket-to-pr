#!/usr/bin/env bash
# ticket-to-pr doctor: is this Mac and this repo ready to run tickets? It changes nothing: each
# problem line says how to fix it. Sourced by run.sh, never run.

DOC_FAIL=0
good() { printf '✅ %s\n' "$*"; }
warn() { printf '⚠️  %s\n' "$*"; }
bad()  { printf '❌ %s\n' "$*"; DOC_FAIL=$((DOC_FAIL + 1)); }
hint() { printf '   → %s\n' "$*"; }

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
  else bad "docker is not reachable and there is no runner VM"; hint "colima start ticket-to-pr --cpu 4 --memory 4 --disk 60"; return 1
  fi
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
  have="$(docker image inspect -f '{{ index .Config.Labels "ticket-to-pr.ca" }}' "$IMAGE" 2>/dev/null || echo missing)"
  [ "$have" != "<no value>" ] && [ -n "$have" ] || have=none
  if [ "$have" = missing ]; then warn "image $IMAGE is not built: the next run builds it (a few minutes)"
  elif [ "$have" != "$id" ]; then warn "image $IMAGE trusts other certificates than $d: the next run rebuilds it"
  else good "image $IMAGE is built"; fi
}

# doctor_agent <name>: the agent's sign-in, as a run checks it.
doctor_agent() {
  local msg
  if msg="$( (export TP_CHECK_ONLY=1; load_agent "$1" && agent_check) 2>&1 )"; then
    good "agent $1 is signed in${TP_MODEL:+ (model $TP_MODEL)}$([ -n "${TP_AGENT:-}" ] && echo ", from TP_AGENT")"
  else
    bad "agent $1 is not ready: ${msg#error: }"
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
  local repo="$1" out default base missing gt kit gate_src=""
  kit="$(kit_dir "$repo")" || true
  if [ -n "$kit" ]; then
    missing="$(kit_missing "$kit" | paste -sd, - | sed 's/,/, /g')"
    if [ -z "$missing" ]; then good "local kit in $LOCAL_KIT (not committed; tickets' PRs carry only the change)"; gate_src="$kit/scripts/check.sh"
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
  # The kit's files against this kit version (update works on them).
  out="$("${HERE%/local}/install.sh" --update --check "$repo" 2>&1)" || true   # exits 1 when stale
  if printf '%s\n' "$out" | grep -qE '^(missing|stale) '; then
    warn "kit files are out of date: $(printf '%s\n' "$out" | grep -E '^(missing|stale) ' | awk '{ f = ($2 == ".gitignore" || $2 == "exclude") ? "ignore lines" : $2; if (!seen[f]++) print f }' | paste -sd, - | sed 's/,/, /g')"
    hint "ticket-to-pr update$([ -n "$kit" ] || echo ', then commit on a branch and open a PR')"
  else good "kit files are current"; fi
  doctor_services "$repo" "$kit"
  # The gate tickets get: does it lint?
  case "$gate_src" in
    '') return 0 ;;
    git:*) gt="$(git -C "$repo" show "${gate_src#git:}:scripts/check.sh" 2>/dev/null)" ;;
    *) gt="$(cat "$gate_src")" ;;
  esac
  gt="$(printf '%s\n' "$gt" | sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p')"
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
  doctor_docker || up=0
  doctor_image "$up"
  doctor_agent "$agent"
  if [ -n "$repo" ]; then doctor_repo "$repo"; else warn "not in a git repo: repo checks skipped (cd into the repo)"; fi
  echo
  if [ "$DOC_FAIL" = 0 ]; then
    echo "Ready.$([ -n "$repo" ] && echo " Run a ticket: ticket-to-pr T-001")"
  else
    echo "$DOC_FAIL problem(s) above (❌) stop a run: fix them, then run ticket-to-pr doctor again."
    return 1
  fi
}
