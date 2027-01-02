#!/usr/bin/env bash
# shellcheck disable=SC2034  # AGENT_ENV, AGENT_CMD and AGENT_HOSTS are read by run.sh, which sources this file
# OpenCode on a model you serve yourself (MLX, vLLM, llama.cpp, LM Studio, Ollama, or a proxy in
# front of them), over its OpenAI-compatible API. No sign-in leaves this Mac: the box gets a config
# file naming your server, and the egress proxy lets it reach that one host:port, nothing else new.
#   TP_LOCAL_MODEL_URL  the server's base URL, e.g. http://192.168.1.79:8080/v1 or
#                       http://host.docker.internal:8080/v1 for a server on this Mac
#   TP_MODEL            the model id the server knows, e.g. qwen3.6-27b
#   TP_LOCAL_MODEL_KEY  optional bearer key, if your proxy wants one (sent only to that server)
# Local models fail differently from hosted ones (tool-call parsing, context limits): measure yours
# with eval/ before trusting it. The contract every agent file meets is in local/agents/README.md.

agent_check() {
  [ -n "${TP_LOCAL_MODEL_URL:-}" ] || die "set TP_LOCAL_MODEL_URL to your model server, e.g. http://host.docker.internal:8080/v1"
  [ -n "${TP_MODEL:-}" ] || die "set TP_MODEL to the model id your server serves"
  case "$TP_LOCAL_MODEL_URL" in http://*|https://*) ;; *) die "TP_LOCAL_MODEL_URL must start with http:// or https://" ;; esac
}

# agent_secrets: the server's key, if any, written into the box's config (for run.sh's leak check).
agent_secrets() { [ -z "${TP_LOCAL_MODEL_KEY:-}" ] || printf '%s\n' "$TP_LOCAL_MODEL_KEY"; }

# The server as a host:port allowlist entry: the only way a private address is ever reachable.
local_model_entry() {
  local rest="${TP_LOCAL_MODEL_URL#*://}" scheme="${TP_LOCAL_MODEL_URL%%://*}" hp
  hp="${rest%%/*}"
  case "$hp" in *:*) printf '%s' "$hp" ;; *) [ "$scheme" = https ] && printf '%s:443' "$hp" || printf '%s:80' "$hp" ;; esac
}

agent_prepare() {  # agent_prepare <home> <run>
  box_path_ok "$1" .config/opencode/opencode.json || die "$1/.config/opencode leads through a link: not written"
  mkdir -p "$1/.config/opencode"
  jq -n --arg url "$TP_LOCAL_MODEL_URL" --arg model "$TP_MODEL" --arg key "${TP_LOCAL_MODEL_KEY:-}" '{
    "$schema": "https://opencode.ai/config.json",
    provider: { local: { npm: "@ai-sdk/openai-compatible", name: "local",
      options: ({ baseURL: $url } + (if $key == "" then {} else { apiKey: $key } end)),
      models: { ($model): {} } } },
    model: ("local/" + $model),
    permission: { edit: "allow", bash: "allow", webfetch: "deny" },
    autoupdate: false, share: "disabled"
  }' > "$1/.config/opencode/opencode.json"
  chmod 600 "$1/.config/opencode/opencode.json"
  # OpenCode fetches @opencode-ai/plugin at a fresh home's first start, and a plugin (the edit check) waits for it,
  # over a minute. Nothing here needs the package: an empty node_modules and this lockfile say it is there.
  mkdir -p "$1/.config/opencode/node_modules"
  echo '{"packages": {"": {"dependencies": {"@opencode-ai/plugin": "*"}}}}' > "$1/.config/opencode/package-lock.json"
  AGENT_ENV=(OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_DISABLE_SHARE=1)
  AGENT_HOSTS=("$(local_model_entry)")
}

# The edit check (local/lib/editcheck.sh), as a plugin, for the session that gets these settings only.
agent_hook() {  # agent_hook <hook dir>
  HOOK_BOX=(-e "OPENCODE_CONFIG_CONTENT={\"plugin\":[\"file:///tp-hook/refuse.js\"${EDIT_HOOK:+,\"file:///tp-hook/edit_check.js\"}]}")
}

agent_command() {  # agent_command <prompt>
  # --format json: the log is OpenCode's events as JSON lines, each step's tokens and cost among them.
  AGENT_CMD=(opencode run --format json "$1")
}

# agent_usage <log>: the tokens and cost in opencode run --format json's step_finish events
# (summed), for local/lib/spend.sh. A model with no price in the config costs 0 there. The box wrote
# the log, of any size: only its last GiB is read (a longer log's earlier steps are not counted), in
# lines of at most 8 MiB, only those that can hold the event reach jq, and jq sums as it reads.
agent_usage() {
  tail -c 1073741824 "$1" | LC_ALL=C cut -b 1-8388608 | LC_ALL=C grep -aF '"step_finish"' | jq -R -n -r \
   'def v(f): [(try f catch empty) | numbers | select(. >= 0)] | add;
    def plus($a; $b): if $b == null then $a elif $a == "-" then $b else $a + $b end;
    def sum(f): reduce f as $x (null; [(. // [$x[] | "-"]), $x] | transpose | map(plus(.[0]; .[1])));
    sum(inputs | fromjson? | objects | select(.type == "step_finish") | .part | objects
      | [v(.tokens.input), v(.tokens.output), v(.tokens.cache.read), v(.tokens.cache.write), v(.cost)]) | values | @tsv'
}

# A .config the box made a link (to this Mac's ~/.config) is never removed through (local/lib/egress.sh).
agent_finish() { box_rm "$1" .config/opencode || true; }  # agent_finish <home> <run>
