#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh, which sources this file
# Codex CLI. Sign-in: `codex login` on this Mac; the box gets a copy of ~/.codex/auth.json. Nothing
# the box wrote ever comes back to this Mac: after a refresh inside the box, run codex login again.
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
  # --json: the log is codex's events as JSON lines, its token counts among them.
  AGENT_CMD=(codex exec --json --dangerously-bypass-approvals-and-sandbox)
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(-m "$TP_MODEL")
  AGENT_CMD+=("$1")
}

# agent_usage <log>: the tokens in codex exec --json's turn.completed events (summed), for
# local/lib/spend.sh. Its input_tokens count the cached ones: input is the rest. No dollars.
agent_usage() {
  jq -R -n -r '[inputs | fromjson? | objects | select(.type == "turn.completed") | .usage | objects]
    | select(length > 0)
    | def n(f): [.[] | try f catch empty | numbers | select(. >= 0)] | if length > 0 then add else "-" end;
    n(.input_tokens) as $in | n(.cached_input_tokens) as $c
    | [(if $in == "-" or $c == "-" then $in else ([$in - $c, 0] | max) end), n(.output_tokens), $c,
       n(.cache_write_input_tokens), "-"] | @tsv' "$1"
}

agent_finish() {  # agent_finish <home> <run>
  # The box controls its copy, so it is never written back to ~/.codex (it could plant tokens or
  # settings there). A copy that changed means Codex refreshed the sign-in inside the box, which may
  # end this Mac's: say so. Compared only as a plain file reached through no link.
  if box_path_ok "$1" .codex/auth.json && [ -f "$1/.codex/auth.json" ] && [ ! -L "$1/.codex/auth.json" ] &&
     ! cmp -s "$1/.codex/auth.json" "$2/.auth.orig"; then
    say "note: Codex refreshed its sign-in inside the box; ~/.codex/auth.json is unchanged (the box's copy is never taken). If codex says your sign-in expired, run codex login on this Mac"
  fi
  box_rm "$1" .codex || true   # a link there goes, its target stays
  rm -rf "$2/.auth.orig"
}
