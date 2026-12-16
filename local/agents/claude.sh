#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh, which sources this file
# Claude Code. Sign-in: a token from `claude setup-token`, kept in the macOS keychain
# (security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w) or the environment
# (on Linux: export CLAUDE_CODE_OAUTH_TOKEN from a file only you can read; see secret_hint).
# The contract every agent file meets is in local/agents/README.md.

agent_check() {
  : "${CLAUDE_CODE_OAUTH_TOKEN:=$(keychain CLAUDE_CODE_OAUTH_TOKEN || true)}"
  [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || die "no Claude token: run claude setup-token, then $(secret_hint CLAUDE_CODE_OAUTH_TOKEN)"
  export CLAUDE_CODE_OAUTH_TOKEN
}

# agent_secrets: the token the box gets, for run.sh's leak check (printed there only, never logged).
agent_secrets() { [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] || printf '%s\n' "$CLAUDE_CODE_OAUTH_TOKEN"; }

agent_prepare() {  # agent_prepare <home> <run>
  box_path_ok "$1" .claude.json || die "$1/.claude.json leads through a link: not written"
  jq -n '{projects: {"/work": {hasTrustDialogAccepted: true}}}' > "$1/.claude.json"
  AGENT_ENV=(CLAUDE_CODE_OAUTH_TOKEN)
  # The hosts its box may reach (local/lib/egress.sh): the API, and the sign-in's token refresh.
  AGENT_HOSTS=(api.anthropic.com platform.claude.com)
}

agent_command() {  # agent_command <prompt>
  AGENT_CMD=(claude -p "$1" --max-turns 150 --permission-mode bypassPermissions)
  # Before --disallowedTools: that flag takes a list and would swallow what follows.
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(--model "$TP_MODEL")
  AGENT_CMD+=(--disallowedTools "Bash(git commit:*)" "Bash(git push:*)" "Bash(gh:*)")
}

agent_finish() {  # agent_finish <home> <run>
  box_rm "$1" .claude.json || true   # never through a link the box planted (local/lib/egress.sh)
}
