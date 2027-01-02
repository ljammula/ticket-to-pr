#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV, AGENT_CMD and AGENT_HOSTS are read by run.sh, which sources this file
# pi (github.com/earendil-works/pi, npm @earendil-works/pi-coding-agent) on a model you serve yourself
# (MLX, oMLX, vLLM, llama.cpp, LM Studio, Ollama, or a proxy in front of them), over its
# OpenAI-compatible API. Same settings as opencode.sh, and the same lock: the box gets a models.json
# naming your server, and the egress proxy lets it reach that one host:port, nothing else new.
#   TP_LOCAL_MODEL_URL  the server's base URL, e.g. http://192.168.1.79:8080/v1 or
#                       http://host.docker.internal:8080/v1 for a server on this Mac
#   TP_MODEL            the model id the server knows, e.g. qwen4-35b-a3b
#   TP_LOCAL_MODEL_KEY  optional bearer key, if your proxy wants one (sent only to that server)
# A reply may take 32K output tokens: at pi's default of 16K, builds were cut off mid-reply. The
# window is 108K: serve at least 140K, so that a full window and a full reply both fit. The repo's own .pi folder (extensions, settings) is never loaded (-na); its AGENTS.md is, as for every agent. The contract is in local/agents/README.md.

agent_check() {
  [ -n "${TP_LOCAL_MODEL_URL:-}" ] || die "set TP_LOCAL_MODEL_URL to your model server, e.g. http://host.docker.internal:8080/v1"
  [ -n "${TP_MODEL:-}" ] || die "set TP_MODEL to the model id your server serves"
  case "$TP_LOCAL_MODEL_URL" in http://*|https://*) ;; *) die "TP_LOCAL_MODEL_URL must start with http:// or https://" ;; esac
}

# agent_secrets: the server's key, if any, written into the box's models.json (for run.sh's leak check).
agent_secrets() { [ -z "${TP_LOCAL_MODEL_KEY:-}" ] || printf '%s\n' "$TP_LOCAL_MODEL_KEY"; }

# The server as a host:port allowlist entry: the only way a private address is ever reachable.
pi_model_entry() {
  local rest="${TP_LOCAL_MODEL_URL#*://}" scheme="${TP_LOCAL_MODEL_URL%%://*}" hp
  hp="${rest%%/*}"
  case "$hp" in *:*) printf '%s' "$hp" ;; *) [ "$scheme" = https ] && printf '%s:443' "$hp" || printf '%s:80' "$hp" ;; esac
}

agent_prepare() {  # agent_prepare <home> <run>
  box_path_ok "$1" .pi/agent/models.json || die "$1/.pi/agent leads through a link: not written"
  mkdir -p "$1/.pi/agent"
  # pi reads "$NAME" and "!command" in apiKey: the key goes in escaped, a literal ($$ and $!). A
  # server with no key still needs a value for pi to offer the model. compat: plain max_tokens and no
  # store field, which local servers take (pi sends OpenAI's own fields to a URL it does not know).
  jq -n --arg url "$TP_LOCAL_MODEL_URL" --arg model "$TP_MODEL" --arg key "${TP_LOCAL_MODEL_KEY:-}" '{
    "$schema": "https://pi.dev/schemas/models.schema.json",
    providers: { local: { baseUrl: $url, api: "openai-completions",
      apiKey: (if $key == "" then "none" else ($key | gsub("\\$"; "$$") | if startswith("!") then "$" + . else . end) end),
      compat: { supportsStore: false, maxTokensField: "max_tokens" },
      models: [ { id: $model, contextWindow: 108000, maxTokens: 32768 } ] } }
  }' > "$1/.pi/agent/models.json"
  chmod 600 "$1/.pi/agent/models.json"
  AGENT_ENV=(PI_OFFLINE=1)
  AGENT_HOSTS=("$(pi_model_entry)")
}

# The edit check (local/lib/editcheck.sh): an extension, loaded by agent_command.
agent_hook() { HOOK_BOX=(); }  # agent_hook <hook dir>

agent_command() {  # agent_command <prompt>
  # --mode json: the log is pi's session events as JSON lines, each reply's usage among them.
  AGENT_CMD=(pi --mode json --no-session --offline -na --provider local --model "$TP_MODEL")
  [ -z "${REFUSE_HOOK:-}" ] || AGENT_CMD+=(-e "$REFUSE_HOOK/refuse.ts")
  [ -z "${EDIT_HOOK:-}" ] || AGENT_CMD+=(-e "$EDIT_HOOK/edit_check.ts")
  AGENT_CMD+=("$1")
}

# agent_usage <log>: the tokens and cost in pi --mode json's message_end events for the model's
# replies (summed), for local/lib/spend.sh. A model with no cost in models.json costs 0 there. The box
# wrote the log, of any size: only its last GiB is read, in lines of at most 8 MiB, only those that
# can hold the event reach jq, and jq sums as it reads.
agent_usage() {
  tail -c 1073741824 "$1" | LC_ALL=C cut -b 1-8388608 | LC_ALL=C grep -aF '"message_end"' | jq -R -n -r \
   'def v(f): [(try f catch empty) | numbers | select(. >= 0)] | add;
    def plus($a; $b): if $b == null then $a elif $a == "-" then $b else $a + $b end;
    def sum(f): reduce f as $x (null; [(. // [$x[] | "-"]), $x] | transpose | map(plus(.[0]; .[1])));
    sum(inputs | fromjson? | objects | select(.type == "message_end") | .message | objects
      | select(.role == "assistant") | .usage | objects
      | [v(.input), v(.output), v(.cacheRead), v(.cacheWrite), v(.cost.total)]) | values | @tsv'
}

# A .pi the box made a link (to this Mac's ~/.pi) is never removed through (local/lib/egress.sh).
agent_finish() { box_rm "$1" .pi || true; }  # agent_finish <home> <run>
