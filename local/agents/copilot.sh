#!/usr/bin/env bash
# GitHub Copilot CLI (npm @github/copilot). Sourced by run.sh; see agents/README.md for the contract.
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh
#
# Sign-in: a fine-grained personal access token with only the account permission "Copilot
# Requests" (github.com/settings/personal-access-tokens/new, Repository access: "Public
# repositories", no repository permissions). It can spend Copilot requests and nothing else: it
# cannot read or push code. A classic or OAuth token (ghp_, gho_) can reach your repos, so it is
# refused. Store it once (Linux: export it from a file only you can read; see secret_hint):
#   security add-generic-password -s ticket-to-pr -a COPILOT_GITHUB_TOKEN -w
# Quota: every prompt and every autopilot continuation spends premium requests (the free plan has
# about 50 a month). run.sh --model picks the model (Copilot Free has no model picker and refuses
# every name but auto, so leave it empty there); TP_COPILOT_CONTINUES caps continuations (default 5). On the free plan, use "plan: skip" tickets: one session per ticket instead of two.

agent_check() {
  : "${COPILOT_GITHUB_TOKEN:=$(keychain COPILOT_GITHUB_TOKEN || true)}"
  [ -n "$COPILOT_GITHUB_TOKEN" ] || die "no Copilot token: create a fine-grained token with only the Copilot Requests permission, then $(secret_hint COPILOT_GITHUB_TOKEN) (local/agents/copilot.sh)"
  case "$COPILOT_GITHUB_TOKEN" in
    github_pat_*) ;;
    *) die "COPILOT_GITHUB_TOKEN must be a fine-grained token (github_pat_...) with only Copilot Requests: a classic or OAuth token can reach your repos from the box" ;;
  esac
  # The prefix does not prove the scope: a fine-grained token can still read and write repos. Ask
  # GitHub what it can see, and refuse it if it sees any private repo.
  local body seen=error
  if body="$(curl -fsS -H "Authorization: Bearer $COPILOT_GITHUB_TOKEN" -H "Accept: application/vnd.github+json" \
       "https://api.github.com/user/repos?visibility=private&per_page=1" 2>/dev/null)"; then
    seen="$(printf '%s' "$body" | jq 'length' 2>/dev/null)" || seen=error
  fi
  case "$seen" in
    0) ;;
    error) die "GitHub refused COPILOT_GITHUB_TOKEN (expired or revoked?): make a new one (local/agents/copilot.sh)" ;;
    *) die "COPILOT_GITHUB_TOKEN can see private repos: it would reach them from the box. Use a token with Repository access \"Public repositories\" and only Copilot Requests" ;;
  esac
  export COPILOT_GITHUB_TOKEN
}

# agent_secrets: the token the box gets, for run.sh's leak check (printed there only, never logged).
agent_secrets() { [ -z "${COPILOT_GITHUB_TOKEN:-}" ] || printf '%s\n' "$COPILOT_GITHUB_TOKEN"; }

agent_prepare() {  # agent_prepare <home> <run>
  export COPILOT_AUTO_UPDATE=false
  AGENT_ENV=(COPILOT_GITHUB_TOKEN COPILOT_AUTO_UPDATE)
  # Copilot's API (api.githubcopilot.com, or api.<plan>.githubcopilot.com), and api.github.com, where
  # the CLI checks the token before anything else (seen in the egress log: with a token in the
  # environment it asks nothing of github.com, whose sign-in pages only /login needs). api.github.com
  # accepts uploads with any token, so it is a way out too (local/README.md, The network lock).
  AGENT_HOSTS=(api.githubcopilot.com .githubcopilot.com api.github.com)
}

agent_command() {  # agent_command <prompt>
  # --allow-all-tools, never COPILOT_ALLOW_ALL=true (that also trusts the repo's own hooks and
  # plugins). No GitHub MCP server, no questions, no self-update. No deny rules for git or gh: a
  # shell gets around them, and the box has no git credentials and no gh to begin with.
  AGENT_CMD=(copilot -p "$1" --allow-all-tools --no-ask-user --disable-builtin-mcps --no-auto-update
    --autopilot --max-autopilot-continues "${TP_COPILOT_CONTINUES:-5}")
  # --model, not COPILOT_MODEL: the CLI ignores the variable silently but refuses a bad flag.
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(--model "$TP_MODEL")
}

agent_finish() {  # agent_finish <home> <run>
  box_rm "$1" .copilot || true   # never through a link the box planted (local/lib/egress.sh)
}
