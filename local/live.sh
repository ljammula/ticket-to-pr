#!/usr/bin/env bash
# Run the tests that need keys, on a PR you have read, and post the result to the PR.
#
#   local/live.sh [--yes] [--no-comment] <repo-dir> <PR number>
#
# The PR's code runs in the same box as run.sh, which now gets the keys named in the default
# branch's .ticket-to-pr/secrets (one name per line). Each value comes from the environment or
# the keychain: security add-generic-password -s ticket-to-pr -a <NAME> -w
# The command is the repo's scripts/check-live.sh. Use test keys with a spending cap.
set -euo pipefail
# shellcheck source=local/lib/box.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/box.sh"
# shellcheck source=local/lib/egress.sh
. "$HERE/lib/egress.sh"   # compose_up: the services get the same checks as a ticket's
# shellcheck source=local/lib/guard.sh
. "$HERE/lib/guard.sh"    # secret_in: no log with a key's value reaches the PR
# shellcheck source=local/lib/prbody.sh
. "$HERE/lib/prbody.sh"   # inert: the log in a fence nothing in it can close
# shellcheck source=local/lib/doctor.sh
. "$HERE/lib/doctor.sh"   # others_running: repo_memory restarts the VM only when no other run is going
# shellcheck source=local/lib/config.sh
. "$HERE/lib/config.sh"   # config_resolve: the box's settings from the files too (live_config)

# live_keys: each key named in .ticket-to-pr/secrets, from the environment or the keychain, for the box
# (env_args) and for the log check (SECRETS); main_live's locals.
live_keys() {
  local n v
  for n in $names; do
    if [ -z "${!n:-}" ]; then
      v="$(keychain "$n" || true)"
      [ -n "$v" ] || die "no value for $n: export it or security add-generic-password -s ticket-to-pr -a $n -w"
      export "$n=$v"
    fi
    env_args+=(-e "$n")
    v="${!n}"; [ "${#v}" -lt 12 ] || { SECRETS+=("$v"); SECRET_FROM+=("$n"); }   # as secrets_add (run.sh)
  done
}

# live_comment: the verdict on the PR, with the log's end unless it holds a key's value; main_live's locals.
live_comment() {
  # A key's value (12 characters or more) anywhere in the log: no log on the PR, only the verdict.
  local hit=""; hit="$(secret_in "$run/live.log")" || hit=""
  {
    # The runner's marker first: claude.yml's fix job and plan feedback skip the runner's own comments.
    echo "<!-- ticket-to-pr live -->"
    echo "[live] $verdict on \`${sha:0:12}\`: \`scripts/check-live.sh\` with keys $(echo "$names" | tr '\n' ' '), run after review."
    if [ -n "$hit" ]; then echo; echo "The log is not posted: it holds the value of a key."
    else
      tail -40 "$run/live.log" > "$run/live-end.log"
      echo; echo '<details><summary>Log (end)</summary>'; echo; inert "$run/live-end.log"; echo '</details>'
    fi
  } > "$run/comment.md"
  [ -z "$hit" ] || say "the log holds the value of ${hit#*$'\t'}: the PR comment says only $verdict (revoke that key if the log went anywhere)"
  (cd "$repo" && gh pr comment "$pr" --body-file "$run/comment.md" >/dev/null)
}

# live_checkout <work> <default branch> <sha>: the PR checked out, git reading .gitattributes from the default
# branch (attr_fresh), never from the PR's files: set before the checkout writes them.
live_checkout() {
  git_min_ok || die "$(git_min_why)"
  attr_fresh "$1" "$(git -C "$1" rev-parse "refs/remotes/origin/$2")"
  git -C "$1" checkout -qf --detach "$3"
}

# live_config <repo> <default branch> <dir>: the box's settings (TP_GATE_TIMEOUT, TP_BOX_MEMORY, TP_BOX_WAIT,
# TP_BOX_CPUS) as a run resolves them, but the repo's files as the default branch has them, kept in <dir>: a PR
# checked out here must not set its own. A limit, memory or wait that is empty in your shell is not set; empty
# TP_BOX_CPUS is every core, as in a run.
live_config() {
  local f
  mkdir -p "$3/.ticket-to-pr"
  for f in config memory; do
    ! git -C "$1" cat-file -e "origin/$2:.ticket-to-pr/$f" 2>/dev/null || git -C "$1" show "origin/$2:.ticket-to-pr/$f" > "$3/.ticket-to-pr/$f"
  done
  for f in TP_GATE_TIMEOUT TP_BOX_MEMORY TP_BOX_WAIT; do [ -n "${!f:-}" ] || unset "$f"; done
  config_resolve "$3"
}

main_live() {
  local yes=0 comment=1
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1; shift ;;
      --no-comment) comment=0; shift ;;
      -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
      -*) die "unknown option $1" ;;
      *) break ;;
    esac
  done
  [ $# = 2 ] || die "usage: live.sh [--yes] [--no-comment] <repo-dir> <PR number>"
  local repo pr; repo="$(cd "$1" && pwd)"; pr="$2"
  case "$pr" in *[!0-9]*) die "PR must be a number" ;; esac

  git -C "$repo" fetch -q origin "+refs/pull/$pr/head:refs/remotes/origin/pr/$pr"
  local default sha
  default="$(git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"; default="${default:-main}"
  sha="$(git -C "$repo" rev-parse "origin/pr/$pr")"

  # Names and dependencies come from the default branch, never from the PR.
  local names
  names="$(git -C "$repo" show "origin/$default:.ticket-to-pr/secrets" 2>/dev/null | sed 's/#.*//' | tr -d ' \r' | grep -E '^[A-Za-z_][A-Za-z0-9_]*$' || true)"
  [ -n "$names" ] || die "origin/$default has no .ticket-to-pr/secrets listing the key names"
  git -C "$repo" cat-file -e "$sha:scripts/check-live.sh" 2>/dev/null || die "PR #$pr has no scripts/check-live.sh"

  say "PR #$pr at ${sha:0:12}: these commits will run with keys $(echo "$names" | tr '\n' ' ')"
  # The subjects are the PR author's text: no escape code may redraw what you are about to approve.
  git -C "$repo" --no-pager log --format='%h %s' "origin/$default..$sha" | term_text >&2
  git -C "$repo" diff --stat "origin/$default...$sha" | tail -1 >&2
  if [ "$yes" != 1 ]; then
    printf 'Have you reviewed exactly this code? Run it with the keys [y/N] ' >&2
    local answer; read -r answer; [ "$answer" = y ] || die "not run"
  fi

  local env_args=() SECRETS=() SECRET_FROM=()
  live_keys

  local stamp run work net=bridge proj="" status=0
  stamp="$(date +%Y%m%d-%H%M%S)"; run="$TP_HOME/runs/$stamp-live-pr$pr"; work="$run/work"
  mkdir -p "$run/home"; chmod 700 "$run"
  live_config "$repo" "$default" "$run/origin-$default"
  # Its own tool cache: the agent's box shares the repo's cache, so an agent could leave a binary or a built
  # package there that would then run here, with keys, without being in the reviewed diff.
  need_docker; repo_memory "$run/origin-$default"; repo_cpus; repo_cache "$repo" tp-live-cache; ensure_image 0
  # The box's settings (.ticket-to-pr/env, no secrets), as runs read them: from the default branch.
  if git -C "$repo" cat-file -e "origin/$default:.ticket-to-pr/env" 2>/dev/null; then
    git -C "$repo" show "origin/$default:.ticket-to-pr/env" > "$run/box.env"; env_args+=(--env-file "$run/box.env")
  fi
  # The box holds keys on the open network: its copy of the repo is the PR's history and the default
  # branch's only (base_fetch, box.sh), never your other branches, stash or dropped commits.
  git init -q "$work"
  if ! { base_fetch "$work" "$repo" "refs/remotes/origin/pr/$pr" "refs/remotes/origin/pr/$pr" "$sha" &&
         git -C "$work" fetch -q --no-tags "$repo" "+refs/remotes/origin/$default:refs/remotes/origin/$default"; }; then
    die "could not copy PR #$pr and origin/$default from $repo"
  fi
  live_checkout "$work" "$default" "$sha"
  if git -C "$repo" cat-file -e "origin/$default:.ticket-to-pr/compose.yml" 2>/dev/null; then
    git -C "$repo" show "origin/$default:.ticket-to-pr/compose.yml" > "$run/compose.yml"
    # Checked like a ticket's (compose_up refuses a build, host paths, .git, other volumes); on the
    # open network, as the live tests need it, but the services get no keys.
    proj="tp-live-$stamp"
    net="$(compose_up "$run/compose.yml" "$proj" "$work")" \
      || { services_down "$run/compose.yml" "$proj"; die "the services in .ticket-to-pr/compose.yml were refused or did not start (see above)"; }
  fi
  say "box: $BOX_MEMORY of memory, ${BOX_CPUS:-all} cores, $GATE_TIMEOUT seconds"
  exec 9>&2   # the terminal, where the wait for room in the VM is said (room_tty)
  box "tp-live-$stamp" "$work" "$run/home" "$net" "$GATE_TIMEOUT" "${env_args[@]}" -- \
    ./scripts/check-live.sh > "$run/live.log" 2>&1 || status=$?
  [ -z "$proj" ] || services_down "$run/compose.yml" "$proj"
  # The PR's code ran in this copy (it could plant git hooks or config there): none of it stays.
  { chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"; } || say "could not remove $work: delete it yourself"

  local verdict=passed; [ "$status" = 0 ] || verdict="failed (exit $status)"
  say "live tests $verdict on ${sha:0:12}; log $run/live.log"
  if [ "$comment" = 1 ]; then live_comment; fi
  [ "$status" = 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main_live "$@"; fi   # sourced by tests
