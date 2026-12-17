#!/usr/bin/env bash
# GitHub Copilot CLI (npm @github/copilot). Sourced by run.sh; see agents/README.md for the contract.
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh
#
# Sign-in, one of two. Either can spend Copilot requests and nothing else: it cannot read or push
# code. A classic or OAuth token (ghp_, gho_, as gh and copilot login make) can reach your repos,
# so it is refused.
# 1. A GitHub App user token (ghu_), where personal access tokens are not allowed: an app with no
#    permissions and Device Flow on, not installed anywhere, then in your own terminal
#      ticket-to-pr login --agent copilot <client id>
#    Step by step: local/README.md, "Copilot through a GitHub App".
#    This keeps the client id, an 8-hour token and a refresh token in the keychain. Each ticket
#    reuses the token while it can last the ticket, else trades the refresh token for a new pair;
#    a refresh retires the old token, so run one batch at a time with this sign-in (a second
#    batch can renew it under the first one's ticket). Sign in again after 6 months unused.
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
  local body seen=error cst=0
  body="$(printf 'Authorization: Bearer %s\n' "$COPILOT_GITHUB_TOKEN" | curl -fsS -H @- -H "Accept: application/vnd.github+json" \
       "https://api.github.com/user/repos?visibility=private&per_page=1" 2>/dev/null)" || cst=$?
  [ "$cst" != 0 ] || seen="$(printf '%s' "$body" | jq 'length' 2>/dev/null)" || seen=unreadable
  # curl exits 22 on an HTTP error (GitHub refused the token); anything else never reached GitHub.
  case "$cst" in 0|22) ;; *) die "could not reach GitHub to check COPILOT_GITHUB_TOKEN (curl exit $cst, $(command -v curl)): a network, proxy or TLS problem, not the token. A curl other than /usr/bin/curl may not trust this Mac's certificates: try PATH=/usr/bin:\$PATH" ;; esac
  case "$seen" in
    0) ;;
    unreadable) die "GitHub's answer could not be read (not the JSON it sends): a proxy in the way? Run: curl -sS https://api.github.com" ;;
    error) die "GitHub refused COPILOT_GITHUB_TOKEN (expired or revoked?): $([ -n "${COPILOT_FROM_APP:-}" ] && echo "sign in again: ticket-to-pr login --agent copilot <client id>" || echo "make a new one") (local/agents/copilot.sh)" ;;
    *) die "COPILOT_GITHUB_TOKEN can see private repos: it would reach them from the box. Use an app with no permissions, or a token with Repository access \"Public repositories\" and only Copilot Requests" ;;
  esac
  export COPILOT_GITHUB_TOKEN
}

# copilot_app_token: set COPILOT_GITHUB_TOKEN from the app sign-in ticket-to-pr login kept. A
# refresh retires the old token at once (tested: 401 straight after), so the kept token is reused
# while it can last one ticket (plan, build and a retry, plus a margin) and is refreshed only
# between tickets. With TP_CHECK_ONLY (doctor) it is refreshed only once expired, when no run can
# still be using it. A lock folder keeps two refreshes from using the same refresh token. Nothing
# kept: no change.
copilot_app_token() {
  local id kept now need lock="$TP_HOME/copilot-token.lock" i got=""
  id="$(keychain COPILOT_APP_CLIENT_ID)" && keychain COPILOT_APP_REFRESH_TOKEN >/dev/null || return 0
  COPILOT_FROM_APP=1
  need=$(( 3 * AGENT_TIMEOUT + 900 ))
  [ -z "${TP_CHECK_ONLY:-}" ] || need=0
  mkdir -p "$TP_HOME"
  for i in $(seq 1 60); do
    mkdir "$lock" 2>/dev/null && { got=1; break; }
    [ -z "$(find "$lock" -maxdepth 0 -mmin +2 2>/dev/null)" ] || rmdir "$lock" 2>/dev/null
    sleep 1
  done
  [ -n "$got" ] || die "another ticket-to-pr is renewing the Copilot sign-in: try again in a minute"
  now="$(date +%s)"
  kept="$(keychain COPILOT_APP_TOKEN || true)"   # <expiry, epoch seconds>:<ghu_ token>
  case "$kept" in
    *[!0-9]*:ghu_*) ;;
    [0-9]*:ghu_*) if [ "${kept%%:*}" -gt $((now + need)) ]; then COPILOT_GITHUB_TOKEN="${kept#*:}"; rmdir "$lock"; return 0; fi ;;
  esac
  ( copilot_refresh "$id" "$now" ) || { rmdir "$lock"; exit 1; }   # its error is already printed
  rmdir "$lock"
  kept="$(keychain COPILOT_APP_TOKEN)"
  COPILOT_GITHUB_TOKEN="${kept#*:}"
}

# copilot_refresh <client id> <now>: trade the kept refresh token for a new token and refresh token,
# both kept in the keychain.
copilot_refresh() {
  local r
  r="$(printf 'client_id=%s&grant_type=refresh_token&refresh_token=%s' "$1" "$(keychain COPILOT_APP_REFRESH_TOKEN)" \
    | curl -fsS -X POST -H 'Accept: application/json' -d @- https://github.com/login/oauth/access_token)" \
    || die "could not reach GitHub to refresh the Copilot sign-in"
  copilot_store "$r" "$2" \
    || die "GitHub did not refresh the Copilot sign-in ($(printf '%s' "$r" | jq -r '.error // "no token in its answer"' 2>/dev/null)): ticket-to-pr login --agent copilot $1"
}

# copilot_store <token response> <now>: keep its refresh token and its access token (with the
# access token's expiry) in the keychain, and set COPILOT_GITHUB_TOKEN. Fails on a response without
# both.
copilot_store() {
  local rt at ttl
  rt="$(printf '%s' "$1" | jq -r '.refresh_token // empty' 2>/dev/null)"
  at="$(printf '%s' "$1" | jq -r '.access_token // empty' 2>/dev/null)"
  ttl="$(printf '%s' "$1" | jq -r '.expires_in // 28800' 2>/dev/null)"
  case "$rt$at" in *[!A-Za-z0-9_]*) return 1 ;; ghr_*ghu_*) ;; *) return 1 ;; esac
  case "$ttl" in ''|*[!0-9]*) ttl=28800 ;; esac
  copilot_put COPILOT_APP_REFRESH_TOKEN "$rt" \
    || die "could not save the new Copilot refresh token in the keychain; the old one no longer works: ticket-to-pr login --agent copilot <client id>"
  copilot_put COPILOT_APP_TOKEN "$(( $2 + ttl )):$at" || die "could not save the Copilot token in the keychain"
  COPILOT_GITHUB_TOKEN="$at"
}

# copilot_put <name> <value>: write a value of the expected shape to the keychain, then read it back
# (security -i can report success on a failed write). -i reads the command from stdin, so the value
# is in no process's arguments.
copilot_put() {
  case "$2" in ''|*[!A-Za-z0-9_.:]*) return 1 ;; esac
  printf 'add-generic-password -U -s ticket-to-pr -a %s -w %s\n' "$1" "$2" | security -i >/dev/null 2>&1
  [ "$(keychain "$1")" = "$2" ]
}

# agent_login <client id>: ticket-to-pr login --agent copilot. GitHub's device flow for the app;
# the person approves it in a browser. Run it in your own terminal, never from an agent.
agent_login() {
  [ $# = 1 ] || die "usage: ticket-to-pr login --agent copilot <client id of your GitHub App> (setup: local/agents/copilot.sh)"
  local id="$1" r dc wait=5 i
  case "$id" in ''|*[!A-Za-z0-9.]*) die "a client id is letters, digits and dots, such as Iv23li... or Iv1.8a61...: copy it from the app's settings page" ;; esac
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
  copilot_store "$r" "$(date +%s)" || die "GitHub sent no refresh token: turn on \"Expire user authorization tokens\" in the app's settings, then sign in again"
  copilot_put COPILOT_APP_CLIENT_ID "$id" || die "could not save the client id in the keychain"
  say "signed in: each run now gets a fresh Copilot token from this app (ticket-to-pr doctor checks it)"
}

agent_prepare() {  # agent_prepare <home> <run>
  # An app sign-in is renewed per ticket, so a long batch never outlives its token.
  [ -z "${COPILOT_FROM_APP:-}" ] || copilot_app_token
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
