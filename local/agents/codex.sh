#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh, which sources this file
# Codex CLI. Sign-in: `codex login` on this Mac; the box gets a copy of ~/.codex/auth.json and a
# refresh made inside the box is handed back, so this Mac stays signed in.
# The contract every agent file meets is in local/agents/README.md.

agent_check() {
  [ -f "$HOME/.codex/auth.json" ] || die "no ~/.codex/auth.json: run codex login"
}

agent_prepare() {  # agent_prepare <home> <run>
  mkdir -p "$1/.codex"
  ( umask 077; cp "$HOME/.codex/auth.json" "$1/.codex/auth.json"; cp "$HOME/.codex/auth.json" "$2/.auth.orig" )
  AGENT_ENV=()
}

agent_command() {  # agent_command <prompt>
  AGENT_CMD=(codex exec --dangerously-bypass-approvals-and-sandbox)
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(-m "$TP_MODEL")
  AGENT_CMD+=("$1")
}

agent_finish() {  # agent_finish <home> <run>
  # Only when the box refreshed it, so a newer sign-in on this Mac is never overwritten. The box
  # wrote it: take it only as a plain file for the same account, never another sign-in.
  local new="$1/.codex/auth.json" acct
  acct="$(jq -r '.tokens.account_id // empty' "$2/.auth.orig" 2>/dev/null || true)"
  if [ -f "$new" ] && [ ! -L "$new" ] && ! cmp -s "$new" "$2/.auth.orig"; then
    if [ -n "$acct" ] && [ "$(jq -r '.tokens.account_id // empty' "$new" 2>/dev/null)" = "$acct" ]; then
      ( umask 077; cp "$new" "$HOME/.codex/auth.json.tp-new" ) && mv "$HOME/.codex/auth.json.tp-new" "$HOME/.codex/auth.json"
    else
      say "the box's Codex sign-in is for another account or unreadable: not copied to ~/.codex/auth.json"
    fi
  fi
  rm -rf "$1/.codex" "$2/.auth.orig"
}
