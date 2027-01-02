#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh, which sources this file
# Codex CLI. Sign-in: `codex login` on this Mac. The login relay (local/lib/relay.sh) holds its access
# token or API key; without the relay the box gets a copy of ~/.codex/auth.json. Nothing the box wrote
# ever comes back to this Mac: after a refresh inside the box, run codex login again.
# The contract every agent file meets is in local/agents/README.md.

agent_check() {
  [ -f "$HOME/.codex/auth.json" ] || die "no ~/.codex/auth.json: run codex login"
  codex_relay
}

# codex_relay: what the login relay needs, from this Mac's auth.json: AGENT_RELAY and the variables it
# names. A ChatGPT sign-in calls the Codex backend, for the account signed in; an API key, the API. Codex
# picks between them the same way. Its refresh token goes nowhere, so with the relay the access
# token must last the ticket (10 days from the last codex login or refresh on this Mac).
codex_relay() {
  local f="$HOME/.codex/auth.json" exp t="${AGENT_TIMEOUT:-3600}"
  if [ "$(jq -r '.auth_mode // (if (.OPENAI_API_KEY // "") != "" then "apikey" else "chatgpt" end)' "$f" 2>/dev/null)" = apikey ]; then
    CODEX_LOGIN="$(jq -r '.OPENAI_API_KEY // empty' "$f")"
    CODEX_ACCOUNT=""   # the key's own organization and project, not one the box names
    AGENT_RELAY=(api.openai.com CODEX_LOGIN "" "POST /v1/responses" "OpenAI-Organization: CODEX_ACCOUNT" "OpenAI-Project: CODEX_ACCOUNT")
  else
    CODEX_LOGIN="$(jq -r '.tokens.access_token // empty' "$f" 2>/dev/null || true)"
    CODEX_ACCOUNT="$(jq -r '.tokens.account_id // empty' "$f" 2>/dev/null || true)"
    AGENT_RELAY=(chatgpt.com CODEX_LOGIN "" "POST /backend-api/codex/responses" "chatgpt-account-id: CODEX_ACCOUNT")
  fi
  relay_on || return 0
  [ -n "$CODEX_LOGIN" ] || die "no token or API key in ~/.codex/auth.json: run codex login"
  # The token says when it ends (a JWT's exp); an API key, or a token that does not say, is taken as it is.
  exp="$(printf '%s' "$CODEX_LOGIN" | jq -R -r 'split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .exp | numbers | floor' 2>/dev/null)" || exp=""
  case "$t" in *[!0-9]*) t=3600 ;; esac
  [ -z "$exp" ] || [ "$exp" -gt $(( $(date +%s) + 3 * 10#$t + 900 )) ] ||
    die "the Codex sign-in on this Mac has expired, or ends before a ticket could: run codex login"
}

# agent_secrets [<home> <run>]: every token string in the sign-in (this Mac's
# ~/.codex/auth.json and, without the relay, the copy kept for the run, and the box's own after a refresh, never through a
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
  codex_relay
  if ! relay_on; then
    box_path_ok "$1" .codex/auth.json || die "$1/.codex leads through a link: not written"
    mkdir -p "$1/.codex"
    ( umask 077; cp "$HOME/.codex/auth.json" "$1/.codex/auth.json"; cp "$HOME/.codex/auth.json" "$2/.auth.orig" )
  fi
  AGENT_ENV=()
  # ChatGPT sign-in: the Codex backend on chatgpt.com and its token refresh; an API key: api.openai.com.
  AGENT_HOSTS=(chatgpt.com auth.openai.com api.openai.com)
}

# The edit check (local/lib/editcheck.sh), as a managed hook: one from the home folder or the repo waits for a person's trust.
codex_hook() {  # codex_hook <event> <script> <seconds>
  printf '[[hooks.%s]]\nmatcher = ".*"\n[[hooks.%s.hooks]]\ntype = "command"\ncommand = "python3 -I /tp-hook/%s stderr"\ntimeout = %s\n' "$1" "$1" "$2" "$3"
}
agent_hook() {  # agent_hook <hook dir>
  { printf '[hooks]\nmanaged_dir = "/tp-hook"\n'
    codex_hook PreToolUse refuse.py 10
    [ -z "${EDIT_HOOK:-}" ] || codex_hook PostToolUse edit_check.py 60; } > "$1/codex.toml"
  HOOK_BOX=(-v "$1/codex.toml:/etc/codex/requirements.toml:ro")
}

agent_command() {  # agent_command <prompt>
  # --json: the log is codex's events as JSON lines, its token counts among them.
  AGENT_CMD=(codex exec --json --dangerously-bypass-approvals-and-sandbox)
  # Its commands in a plain shell, as the other agents run theirs: a login shell reads Debian's /etc/profile, which
  # sets PATH anew, without the image's Go.
  AGENT_CMD+=(-c allow_login_shell=false)
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(-m "$TP_MODEL")
  # With the login relay: a model provider of its own, at the relay, its key the placeholder (Codex's own
  # provider asks for more of the account than the relay passes on). No WebSocket: the relay takes plain calls.
  if relay_on; then
    local p="model_providers.login-relay" path="${AGENT_RELAY[3]#POST }"
    AGENT_CMD+=(-c 'model_provider="login-relay"' -c "$p.name=\"login relay\"" -c "$p.base_url=\"$RELAY_ADDR${path%/responses}\""
      -c "$p.env_key=\"${AGENT_RELAY[1]}\"" -c "$p.wire_api=\"responses\"" -c "$p.supports_websockets=false")
  fi
  AGENT_CMD+=("$1")
}

# agent_usage <log>: the tokens in codex exec --json's turn.completed events (summed), for
# local/lib/spend.sh. Its input_tokens count the cached ones: input is the rest. No dollars. The box
# wrote the log, of any size: only its last GiB is read, in lines of at most 8 MiB, only those that
# can hold the event reach jq, and jq sums as it reads (a turn ends with its event).
agent_usage() {
  tail -c 1073741824 "$1" | LC_ALL=C cut -b 1-8388608 | LC_ALL=C grep -aF '"turn.completed"' | jq -R -n -r \
   'def v(f): [(try f catch empty) | numbers | select(. >= 0)] | add;
    def plus($a; $b): if $b == null then $a elif $a == "-" then $b else $a + $b end;
    def sum(f): reduce f as $x (null; [(. // [$x[] | "-"]), $x] | transpose | map(plus(.[0]; .[1])));
    sum(inputs | fromjson? | objects | select(.type == "turn.completed") | .usage | objects
      | [v(.input_tokens), v(.cached_input_tokens), v(.output_tokens), v(.cache_write_input_tokens)]) | values
    | .[0] as $in | .[1] as $c
    | [(if $in == "-" or $c == "-" then $in else ([$in - $c, 0] | max) end), .[2], $c, .[3], "-"] | @tsv'
}

agent_finish() {  # agent_finish <home> <run>
  # The box controls its copy, so it is never written back to ~/.codex (it could plant tokens or
  # settings there). A copy that changed means Codex refreshed the sign-in inside the box, which may
  # end this Mac's: say so. Compared only as a plain file reached through no link.
  if [ -f "$2/.auth.orig" ] && box_path_ok "$1" .codex/auth.json && [ -f "$1/.codex/auth.json" ] && [ ! -L "$1/.codex/auth.json" ] &&
     ! cmp -s "$1/.codex/auth.json" "$2/.auth.orig"; then
    say "note: Codex refreshed its sign-in inside the box; ~/.codex/auth.json is unchanged (the box's copy is never taken). If codex says your sign-in expired, run codex login on this Mac"
  fi
  box_rm "$1" .codex || true   # a link there goes, its target stays
  rm -rf "$2/.auth.orig"
}
