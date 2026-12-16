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
  # --output-format json: the log is the result as JSON (its text in .result), with the spend in it.
  AGENT_CMD=(claude -p "$1" --output-format json --max-turns 150 --permission-mode bypassPermissions)
  # Before --disallowedTools: that flag takes a list and would swallow what follows.
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(--model "$TP_MODEL")
  AGENT_CMD+=(--disallowedTools "Bash(git commit:*)" "Bash(git push:*)" "Bash(gh:*)")
}

# agent_usage <log>: the spend in claude -p --output-format json's result line (usage and
# total_cost_usd; summed if the log holds several), for local/lib/spend.sh. Numbers only.
agent_usage() {
  jq -R -n -r '[inputs | fromjson? | objects | select(.type == "result")] | select(length > 0)
    | def n(f): [.[] | try f catch empty | numbers | select(. >= 0)] | if length > 0 then add else "-" end;
    [n(.usage.input_tokens), n(.usage.output_tokens), n(.usage.cache_read_input_tokens),
     n(.usage.cache_creation_input_tokens), n(.total_cost_usd)] | @tsv' "$1"
}

agent_finish() {  # agent_finish <home> <run>
  box_rm "$1" .claude.json || true   # never through a link the box planted (local/lib/egress.sh)
}
