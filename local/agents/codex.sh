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
  # ChatGPT sign-in: the Codex backend on chatgpt.com and its token refresh; an API key: api.openai.com.
  AGENT_HOSTS=(chatgpt.com auth.openai.com api.openai.com)
}

agent_command() {  # agent_command <prompt>
  AGENT_CMD=(codex exec --dangerously-bypass-approvals-and-sandbox)
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(-m "$TP_MODEL")
  AGENT_CMD+=("$1")
}

agent_finish() {  # agent_finish <home> <run>
  # Only when the box refreshed it, so a newer sign-in on this Mac is never overwritten.
  if [ -f "$1/.codex/auth.json" ] && ! cmp -s "$1/.codex/auth.json" "$2/.auth.orig"; then
    ( umask 077; cp "$1/.codex/auth.json" "$HOME/.codex/auth.json.tp-new" ) && mv "$HOME/.codex/auth.json.tp-new" "$HOME/.codex/auth.json"
  fi
  rm -rf "$1/.codex" "$2/.auth.orig"
}
