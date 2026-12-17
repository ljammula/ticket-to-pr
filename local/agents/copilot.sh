#!/usr/bin/env bash
# GitHub Copilot CLI (npm @github/copilot). Sourced by run.sh; see agents/README.md for the contract.
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh
#
# Sign-in, one of two. Either can spend Copilot requests and nothing else: it cannot read or push
# code. A classic or OAuth token (ghp_, gho_, as gh and copilot login make) can reach your repos,
# so it is refused.
# 1. A GitHub App user token (ghu_), where personal access tokens are not allowed. Register an app
#    once (github.com/settings/apps/new, or your org's): any name, Homepage URL https://github.com,
#    no callback URL, Webhook off, "Enable Device Flow" on, no repository, organization or account
#    permissions; do not install it. Then, in your own terminal, with the app's Client ID:
#      ticket-to-pr login --agent copilot <client id>
#    This keeps the client id and a refresh token in the keychain; each run trades the refresh
#    token for a fresh 8-hour token (and a new refresh token). Sign in again after 6 months unused,
#    or if two runs refreshed at once.
# 2. A fine-grained personal access token with only the account permission "Copilot Requests"
#    (github.com/settings/personal-access-tokens/new, Repository access: "Public repositories",
#    no repository permissions). Store it once; it wins over 1:
#      security add-generic-password -s ticket-to-pr -a COPILOT_GITHUB_TOKEN -w
# Quota: every prompt and every autopilot continuation spends premium requests (the free plan has
# about 50 a month). run.sh --model picks the model (Copilot Free has no model picker and refuses
# every name but auto, so leave it empty there); TP_COPILOT_CONTINUES caps continuations (default 5). On the free plan, use "plan: skip" tickets: one session per ticket instead of two.

agent_check() {
  : "${COPILOT_GITHUB_TOKEN:=$(keychain COPILOT_GITHUB_TOKEN || true)}"
  [ -n "$COPILOT_GITHUB_TOKEN" ] || copilot_app_token
  [ -n "$COPILOT_GITHUB_TOKEN" ] || die "no Copilot sign-in: ticket-to-pr login --agent copilot <client id of your GitHub App>, or a fine-grained token with only Copilot Requests (both: local/agents/copilot.sh)"
  case "$COPILOT_GITHUB_TOKEN" in
    github_pat_*|ghu_*) ;;
    *) die "COPILOT_GITHUB_TOKEN must be a GitHub App user token (ghu_...) or a fine-grained token (github_pat_...) with only Copilot Requests: a classic or OAuth token can reach your repos from the box" ;;
  esac
  # The prefix does not prove the scope: a fine-grained token, or an app with repository
  # permissions, can still read and write repos. Ask GitHub what it can see, and refuse it if it
  # sees any private repo.
  local body seen=error
  if body="$(printf 'Authorization: Bearer %s\n' "$COPILOT_GITHUB_TOKEN" | curl -fsS -H @- -H "Accept: application/vnd.github+json" \
       "https://api.github.com/user/repos?visibility=private&per_page=1" 2>/dev/null)"; then
    seen="$(printf '%s' "$body" | jq 'length' 2>/dev/null)" || seen=error
  fi
  case "$seen" in
    0) ;;
    error) die "GitHub refused COPILOT_GITHUB_TOKEN (expired or revoked?): make a new one (local/agents/copilot.sh)" ;;
    *) die "COPILOT_GITHUB_TOKEN can see private repos: it would reach them from the box. Use an app with no permissions, or a token with Repository access \"Public repositories\" and only Copilot Requests" ;;
  esac
  export COPILOT_GITHUB_TOKEN
}

# copilot_app_token: set COPILOT_GITHUB_TOKEN from the refresh token ticket-to-pr login kept, and
# keep the new refresh token (GitHub retires the old one as it answers). Nothing kept: no change.
copilot_app_token() {
  local id rt r
  id="$(keychain COPILOT_APP_CLIENT_ID)" && rt="$(keychain COPILOT_APP_REFRESH_TOKEN)" || return 0
  r="$(printf 'client_id=%s&grant_type=refresh_token&refresh_token=%s' "$id" "$rt" \
    | curl -fsS -X POST -H 'Accept: application/json' -d @- https://github.com/login/oauth/access_token)" \
    || die "could not reach GitHub to refresh the Copilot sign-in"
  copilot_keep "$r" || die "the Copilot sign-in has expired or was used by another run: ticket-to-pr login --agent copilot $id"
  COPILOT_GITHUB_TOKEN="$(printf '%s' "$r" | jq -r .access_token)"
}

# copilot_keep <token response>: keep its refresh token in the keychain (-i reads the command from
# stdin, so the token is not in any process's arguments). Fails on a response without one.
copilot_keep() {
  local rt
  rt="$(printf '%s' "$1" | jq -r '.refresh_token // empty' 2>/dev/null)"
  case "$rt" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
  printf 'add-generic-password -U -s ticket-to-pr -a COPILOT_APP_REFRESH_TOKEN -w %s\n' "$rt" | security -i >/dev/null \
    || die "could not save the new Copilot refresh token in the keychain; the old one no longer works: ticket-to-pr login --agent copilot <client id>"
}

# agent_login <client id>: ticket-to-pr login --agent copilot. GitHub's device flow for the app;
# the person approves it in a browser. Run it in your own terminal, never from an agent.
agent_login() {
  [ $# = 1 ] || die "usage: ticket-to-pr login --agent copilot <client id of your GitHub App> (setup: local/agents/copilot.sh)"
  local id="$1" r dc wait=5 i
  case "$id" in ''|*[!A-Za-z0-9]*) die "a client id is letters and digits, such as Iv23li...: copy it from the app's settings page" ;; esac
  r="$(printf 'client_id=%s' "$id" | curl -fsS -X POST -H 'Accept: application/json' -d @- https://github.com/login/device/code)" \
    || die "could not reach GitHub"
  dc="$(printf '%s' "$r" | jq -r '.device_code // empty')"
  [ -n "$dc" ] || die "GitHub refused client id $id ($(printf '%s' "$r" | jq -r '.error // "no reason"')): check the app's Client ID and that Device Flow is on"
  say "open $(printf '%s' "$r" | jq -r .verification_uri) and enter $(printf '%s' "$r" | jq -r .user_code)"
  for i in $(seq 1 180); do
    sleep "$wait"
    r="$(printf 'client_id=%s&device_code=%s&grant_type=urn:ietf:params:oauth:grant-type:device_code' "$id" "$dc" \
      | curl -fsS -X POST -H 'Accept: application/json' -d @- https://github.com/login/oauth/access_token)" || continue
    case "$(printf '%s' "$r" | jq -r '.error // "none"')" in
      none) break ;;
      authorization_pending) ;;
      slow_down) wait=$((wait + 5)) ;;
      *) die "sign-in failed: $(printf '%s' "$r" | jq -r .error)" ;;
    esac
  done
  [ "$(printf '%s' "$r" | jq -r '.error // "none"')" = none ] || die "sign-in timed out after $i tries: run it again"
  copilot_keep "$r" || die "GitHub sent no refresh token: turn on \"Expire user authorization tokens\" in the app's settings, then sign in again"
  printf 'add-generic-password -U -s ticket-to-pr -a COPILOT_APP_CLIENT_ID -w %s\n' "$id" | security -i >/dev/null || die "could not save the client id in the keychain"
  say "signed in: each run now gets a fresh Copilot token from this app (ticket-to-pr doctor checks it)"
}

agent_prepare() {  # agent_prepare <home> <run>
  export COPILOT_AUTO_UPDATE=false
  AGENT_ENV=(COPILOT_GITHUB_TOKEN COPILOT_AUTO_UPDATE)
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
  rm -rf "$1/.copilot"
}
