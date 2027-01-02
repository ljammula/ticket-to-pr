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
  # A command may run as long as the gate may. Past its limit (2 minutes by default) Claude Code moves
  # a command to the background, and an agent that waits there for a slow gate can idle for as long again.
  AGENT_ENV=(CLAUDE_CODE_OAUTH_TOKEN "BASH_DEFAULT_TIMEOUT_MS=$((GATE_TIMEOUT * 1000))" "BASH_MAX_TIMEOUT_MS=$((GATE_TIMEOUT * 1000))")
  # The hosts its box may reach (local/lib/egress.sh): the API, and the sign-in's token refresh.
  AGENT_HOSTS=(api.anthropic.com platform.claude.com)
  # With the login relay (local/lib/relay.sh) the token stays out of the box and those hosts out of its reach.
  AGENT_RELAY=(api.anthropic.com CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_BASE_URL "POST /v1/messages" "POST /v1/messages/count_tokens")
}

# The hooks (local/lib/hooks.sh): claude_settings holds all of them.
agent_hook() { HOOK_BOX=(); }  # agent_hook <hook dir>

# claude_settings: what --settings takes, as JSON ({} for nothing): one for all, for Claude Code takes the last it is given.
claude_settings() {
  # WebFetch asks api.anthropic.com about each domain first, which the box cannot reach with the login relay: the
  # network lock's list, which is on whenever the relay is, decides instead.
  # A command that edits and then fails is an edit too.
  jq -cn --arg relay "$(relay_on && echo on)" --arg hook "${EDIT_HOOK:-}" --arg refuse "${REFUSE_HOOK:-}" '
    def on($script; $secs): [{matcher: "Edit|MultiEdit|Write|NotebookEdit|Bash",
      hooks: [{type: "command", command: "python3 -I \($script) stderr", timeout: $secs}]}];
    (if $relay == "on" then {skipWebFetchPreflight: true} else {} end)
    + ((if $refuse == "" then {} else {PreToolUse: on("\($refuse)/refuse.py"; 10)} end)
       + (if $hook == "" then {} else on("\($hook)/edit_check.py"; 60) | {PostToolUse: ., PostToolUseFailure: .} end)
       | if . == {} then {} else {hooks: .} end)'
}

agent_command() {  # agent_command <prompt>
  # --output-format json: the log is the result as JSON (its text in .result), with the spend in it.
  AGENT_CMD=(claude -p "$1" --output-format json --max-turns 150 --permission-mode bypassPermissions)
  # Before --disallowedTools: that flag takes a list and would swallow what follows.
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(--model "$TP_MODEL")
  local s; s="$(claude_settings)"
  [ "$s" = '{}' ] || AGENT_CMD+=(--settings "$s")
  AGENT_CMD+=(--disallowedTools "Bash(git commit:*)" "Bash(git push:*)" "Bash(gh:*)")
}

# claude_results <log>: the lines that can hold a result, capped (see agent_usage).
claude_results() { tail -c 1073741824 "$1" | LC_ALL=C cut -b 1-8388608 | LC_ALL=C grep -aF '"result"'; }

# agent_usage <log>: the spend in claude -p --output-format json's result line (total_cost_usd and
# modelUsage, the whole session's; usage, only the last turn's when a background command woke the
# agent again, where there is no modelUsage; summed if the log holds several), for local/lib/spend.sh. Numbers only. The box
# wrote the log, of any size: only its last GiB is read, in lines of at most 8 MiB, only those that
# can hold a result reach jq, and jq sums as it reads (the result line ends the log).
agent_usage() {
  claude_results "$1" | jq -R -n -r \
   'def v(f): [(try f catch empty) | numbers | select(. >= 0)] | add;
    def tokens(m; u): v(.modelUsage[] | m) // v(.usage | u);
    def plus($a; $b): if $b == null then $a elif $a == "-" then $b else $a + $b end;
    def sum(f): reduce f as $x (null; [(. // [$x[] | "-"]), $x] | transpose | map(plus(.[0]; .[1])));
    sum(inputs | fromjson? | objects | select(.type == "result") | [tokens(.inputTokens; .input_tokens), tokens(.outputTokens; .output_tokens),
      tokens(.cacheReadInputTokens; .cache_read_input_tokens), tokens(.cacheCreationInputTokens; .cache_creation_input_tokens), v(.total_cost_usd)]) | values | @tsv'
}

# agent_models <log>: the models the result line names (modelUsage), one per line; from the same lines.
agent_models() {
  claude_results "$1" | jq -R -n -r 'inputs | fromjson? | objects | select(.type == "result") | .modelUsage | objects | keys_unsorted[:20][]'
}

agent_finish() {  # agent_finish <home> <run>
  box_rm "$1" .claude.json || true   # never through a link the box planted (local/lib/egress.sh)
}
