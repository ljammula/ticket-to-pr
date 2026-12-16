#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh, which sources this file
# Codex CLI. Sign-in: `codex login` on this Mac; the box gets a copy of ~/.codex/auth.json and a
# refresh made inside the box is handed back, so this Mac stays signed in.
# The contract every agent file meets is in local/agents/README.md.

agent_check() {
  [ -f "$HOME/.codex/auth.json" ] || die "no ~/.codex/auth.json: run codex login"
}

# agent_secrets [<home> <run>]: every token string in the sign-in the box gets (this Mac's
# ~/.codex/auth.json, the copy kept for the run, and the box's own after a refresh, never through a
# link), for run.sh's leak check: printed there only, never logged.
agent_secrets() {
  local f
  for f in "$HOME/.codex/auth.json" ${2:+"$2/.auth.orig"} ${1:+"$1/.codex/auth.json"}; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    [ "$f" != "${1:-}/.codex/auth.json" ] || box_path_ok "$1" .codex/auth.json || continue
    jq -r '.OPENAI_API_KEY // empty, (.tokens // {} | to_entries[] | select(.key != "account_id") | .value
      | strings)' "$f" 2>/dev/null
  done
}

agent_prepare() {  # agent_prepare <home> <run>
  box_path_ok "$1" .codex/auth.json || die "$1/.codex leads through a link: not written"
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

# codex_account <file>: the sign-in's account (ChatGPT account id, or API key), or nothing.
codex_account() { jq -er '[.tokens.account_id // "", .OPENAI_API_KEY // ""] | select(.[0] != "" or .[1] != "") | @json' "$1" 2>/dev/null; }

agent_finish() {  # agent_finish <home> <run>
  # Only when the box refreshed it, so a newer sign-in on this Mac is never overwritten. The box
  # wrote it, so it comes back only as a plain JSON file of the same account: a link (to a file
  # of this Mac's) or another account's sign-in (this Mac's codex would then work for someone
  # else) stays out. A .codex the box made a link (to this Mac's ~/.codex) is never read through.
  local got="$2/.auth.new"
  rm -rf "$got"
  if ! box_path_ok "$1" .codex; then
    say "warning: the box made .codex a link: not followed, ~/.codex/auth.json is unchanged"
  else mv "$1/.codex/auth.json" "$got" 2>/dev/null || true; fi   # the rename takes a link, not its target
  if [ -L "$got" ] || { [ -e "$got" ] && [ ! -f "$got" ]; }; then
    say "warning: the box left .codex/auth.json as something other than a file: ~/.codex/auth.json is unchanged"
  elif [ -f "$got" ] && ! cmp -s "$got" "$2/.auth.orig"; then
    if [ -n "$(codex_account "$2/.auth.orig")" ] && [ "$(codex_account "$got")" = "$(codex_account "$2/.auth.orig")" ]; then
      ( umask 077; cp "$got" "$HOME/.codex/auth.json.tp-new" ) && mv "$HOME/.codex/auth.json.tp-new" "$HOME/.codex/auth.json"
    else
      say "warning: the box left a Codex sign-in that is not a refresh of yours (not JSON, or another account): ~/.codex/auth.json is unchanged"
    fi
  fi
  box_rm "$1" .codex || true   # a link there goes, its target stays
  rm -rf "$2/.auth.orig" "$got"
}
