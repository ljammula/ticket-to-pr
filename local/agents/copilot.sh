#!/usr/bin/env bash
# GitHub Copilot CLI (npm @github/copilot). Sourced by run.sh; see agents/README.md for the contract.
# shellcheck disable=SC2034  # AGENT_ENV and AGENT_CMD are read by run.sh
#
# Sign-in, one of two. Either can spend Copilot requests and nothing else: it cannot read or push
# code. A classic or OAuth token (ghp_, gho_, as gh and copilot login make) can reach your repos,
# so it is refused.
# 1. A GitHub App user token (ghu_), where personal access tokens are not allowed: an app with no
#    permissions and Device Flow on, not installed anywhere (agent_check refuses one that is, or
#    one GitHub lets read your SSH keys), then in your own terminal
#      ticket-to-pr login --agent copilot <client id>
#    Step by step: local/README.md, "Copilot through a GitHub App".
#    This keeps the client id, an 8-hour token and a refresh token in the keychain. Each ticket
#    reuses the token while it can last the ticket, else trades the refresh token for a new pair;
#    a refresh retires the old token, so run one batch at a time with this sign-in (a second
#    batch can renew it under the first one's ticket). Sign in again after 6 months unused.
# 2. A fine-grained personal access token with only the account permission "Copilot Requests"
#    (github.com/settings/personal-access-tokens/new, Repository access: "Public repositories",
#    no repository permissions; agent_check refuses one GitHub lets read your SSH keys). Store it once; it wins over 1:
#      security add-generic-password -s ticket-to-pr -a COPILOT_GITHUB_TOKEN -w
#    (Linux: export it from a file only you can read; see secret_hint. Sign-in 1 needs the macOS keychain.)
# Either way only the token goes into the box (AGENT_ENV), with the network lock's Copilot hosts
# (AGENT_HOSTS). Sign-in 1's client id and refresh token stay in the keychain: the refresh and the
# device flow (github.com/login/...) run on this Mac, never in the box, and the box cannot reach github.com.
# Quota: every prompt and every autopilot continuation spends premium requests (the free plan has
# about 50 a month). run.sh --model picks the model (Copilot Free has no model picker and refuses
# every name but auto, so leave it empty there); TP_COPILOT_CONTINUES caps continuations (default 5). On the free plan, use "plan: skip" tickets: one session per ticket instead of two.

# copilot_app_nowhere: stop unless the GitHub App behind a ghu_ token is installed nowhere (agent_check).
copilot_app_nowhere() {
  local body seen=error
  if body="$(printf 'Authorization: Bearer %s\n' "$COPILOT_GITHUB_TOKEN" | curl -fsS -H @- -H "Accept: application/vnd.github+json" \
       "https://api.github.com/user/installations?per_page=1" 2>/dev/null)"; then
    seen="$(printf '%s' "$body" | jq -e '.total_count | numbers' 2>/dev/null)" || seen=error
  fi
  case "$seen" in
    0) ;;
    error) die "could not ask GitHub where the Copilot app is installed (local/agents/copilot.sh)" ;;
    *) die "the GitHub App behind COPILOT_GITHUB_TOKEN is installed on an account or organization: from the box it could act on those repos. Uninstall it (github.com/settings/installations); the sign-in needs no installation" ;;
  esac
}

agent_check() {
  : "${COPILOT_GITHUB_TOKEN:=$(keychain COPILOT_GITHUB_TOKEN || true)}"
  [ -n "$COPILOT_GITHUB_TOKEN" ] || copilot_app_token
  if [ -z "$COPILOT_GITHUB_TOKEN" ]; then
    local how; how="create a fine-grained token with only the Copilot Requests permission, then $(secret_hint COPILOT_GITHUB_TOKEN)"
    # The app sign-in keeps its tokens in the macOS keychain: offered only where there is one.
    ! command -v security >/dev/null 2>&1 || how="ticket-to-pr login --agent copilot <client id of your GitHub App>, or $how"
    die "no Copilot sign-in: $how (local/agents/copilot.sh)"
  fi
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
  # Seeing no private repo is not enough. An account permission (Git SSH keys) could add a key that
  # pushes to every repo you can: GitHub must refuse the token your keys (403). An app installed
  # somewhere acts on those repos with its permissions: the app must be installed nowhere.
  local code
  code="$(printf 'Authorization: Bearer %s\n' "$COPILOT_GITHUB_TOKEN" | curl -sS -o /dev/null -w '%{http_code}' -H @- \
    -H "Accept: application/vnd.github+json" https://api.github.com/user/keys 2>/dev/null)" || code=error
  [ "$code" = 403 ] || die "GitHub did not refuse COPILOT_GITHUB_TOKEN your SSH keys (HTTP $code): it may be able to add one and push to your repos from the box. Use an app or a token with no permission but Copilot Requests (local/agents/copilot.sh)"
  case "$COPILOT_GITHUB_TOKEN" in ghu_*) copilot_app_nowhere ;; esac
  export COPILOT_GITHUB_TOKEN
}

# agent_secrets: the token the box gets, for run.sh's leak check (printed there only, never logged).
# The app's refresh token never enters the box.
agent_secrets() { [ -z "${COPILOT_GITHUB_TOKEN:-}" ] || printf '%s\n' "$COPILOT_GITHUB_TOKEN"; }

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
  command -v security >/dev/null 2>&1 || die "this sign-in keeps its tokens in the macOS keychain: on this machine use a fine-grained token with only Copilot Requests, then $(secret_hint COPILOT_GITHUB_TOKEN)"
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
  # Copilot's API (api.githubcopilot.com, or api.<plan>.githubcopilot.com), and api.github.com, where
  # the CLI checks the token before anything else (seen in the egress log: with a token in the
  # environment it asks nothing of github.com, whose sign-in pages only /login needs). An app's user
  # token (ghu_) needs no other host: it is renewed on this Mac (copilot_app_token), not in the box.
  # api.github.com accepts uploads with any token, so it is a way out too (local/README.md, The network lock).
  AGENT_HOSTS=(api.githubcopilot.com .githubcopilot.com api.github.com)
}

# The hooks (local/lib/hooks.sh): Copilot passes on only what a hook says as JSON. A hook of the home folder, since
# one in /etc/github-copilot/policy.d runs only when root owns the file, which no mount from this machine gives it.
agent_hook() {  # agent_hook <hook dir> <home>
  box_rm "$2" .copilot/hooks || return 1   # what the last session left there, a link too
  mkdir -p "$2/.copilot/hooks"; : > "$2/.copilot/hooks/ticket-to-pr.json"   # the mount's place: docker would make it as root
  jq -n --arg edit "${EDIT_HOOK:-}" 'def run($script; $secs): [{type: "command", bash: "python3 -I /tp-hook/\($script) copilot", timeoutSec: $secs}];
    {version: 1, hooks: ({preToolUse: run("refuse.py"; 10)} + if $edit == "" then {} else {postToolUse: run("edit_check.py"; 60)} end)}' > "$1/copilot.json"
  HOOK_BOX=(-v "$1/copilot.json:/home/agent/.copilot/hooks/ticket-to-pr.json:ro")
}

agent_command() {  # agent_command <prompt>
  # --allow-all-tools, never COPILOT_ALLOW_ALL=true (that also trusts the repo's own hooks and
  # plugins). No GitHub MCP server, no questions, no self-update. No deny rules for git or gh: a
  # shell gets around them, and the box has no git credentials and no gh to begin with.
  AGENT_CMD=(copilot -p "$1" --allow-all-tools --no-ask-user --disable-builtin-mcps --no-auto-update
    --autopilot --max-autopilot-continues "${TP_COPILOT_CONTINUES:-5}"
    --usage-output-file "/home/agent/$COPILOT_USAGE")   # the box's $HOME (local/lib/box.sh), for agent_usage
  # --model, not COPILOT_MODEL: the CLI ignores the variable silently but refuses a bad flag.
  [ -z "${TP_MODEL:-}" ] || AGENT_CMD+=(--model "$TP_MODEL")
}

COPILOT_USAGE=.tp-copilot-usage.json

# agent_usage <log> [<home>]: the tokens in the usage file copilot writes when the session ends
# (<home>/$COPILOT_USAGE, read once and removed, never through a link; with no <home>, <log> is such
# a file), summed over its models, for local/lib/spend.sh. Its inputTokens count the cached ones:
# input is the rest. Copilot bills in premium requests or AI credits: no dollars.
agent_usage() {
  local f="$1"
  if [ -n "${2:-}" ]; then
    f="$2/$COPILOT_USAGE"
    # The box wrote it: a plain file reached through no link, and small.
    box_path_ok "$2" "$COPILOT_USAGE" && [ -f "$f" ] && [ ! -L "$f" ] && [ "$(wc -c < "$f")" -lt 1000000 ] \
      || { box_rm "$2" "$COPILOT_USAGE" || true; return 1; }
  fi
  jq -n -r '[inputs | objects | .modelMetrics | objects | .[] | objects | .usage | objects] | select(length > 0)
    | def n(f): [.[] | try f catch empty | numbers | select(. >= 0)] | if length > 0 then add else "-" end;
    n(.inputTokens) as $in | n(.cacheReadTokens) as $r | n(.cacheWriteTokens) as $w
    | [(if $in == "-" then $in else ([$in - ([$r, $w] | map(numbers) | add // 0), 0] | max) end), n(.outputTokens), $r, $w, "-"]
    | @tsv' "$f"
  [ -z "${2:-}" ] || box_rm "$2" "$COPILOT_USAGE" || true
}

agent_finish() {  # agent_finish <home> <run>
  box_rm "$1" .copilot || true   # never through a link the box planted (local/lib/egress.sh)
  box_rm "$1" "$COPILOT_USAGE" || true
}
