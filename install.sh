#!/usr/bin/env bash
# Copy the ticket-to-pr files into a Go repo. Never overwrites a file that exists
# (pass --force to replace the workflow stubs only). Run from anywhere:
#   ./install.sh [--force] /path/to/repo
set -euo pipefail

force=0
if [ "${1:-}" = "--force" ]; then force=1; shift; fi
target="${1:?usage: install.sh [--force] /path/to/repo}"
here="$(cd "$(dirname "$0")" && pwd)"
tpl="$here/template"
[ -d "$target/.git" ] || { echo "not a git repo: $target" >&2; exit 1; }

copy() {  # copy <relative path>
  local rel="$1" src="$tpl/$1" dst="$target/$1"
  if [ -e "$dst" ]; then
    if [ "$force" = 1 ] && [[ "$rel" == .github/workflows/* ]]; then
      cp "$src" "$dst"; echo "replaced  $rel"
    else
      echo "kept      $rel (exists)"
    fi
  else
    mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"; echo "added     $rel"
  fi
}

(cd "$tpl" && find . -type f ! -name AGENTS-ticket-section.md | sed 's#^\./##' | sort) | while read -r rel; do
  copy "$rel"
done
chmod +x "$target/scripts/check.sh"

if [ ! -f "$target/AGENTS.md" ]; then
  printf '# AGENTS.md\n\nDescribe the repo, its layout and its commands here.\n' > "$target/AGENTS.md"
  echo "added     AGENTS.md (fill in the repo description)"
fi
if grep -q '^## How to work a ticket' "$target/AGENTS.md"; then
  echo "kept      AGENTS.md ticket section (exists)"
else
  cat "$tpl/AGENTS-ticket-section.md" >> "$target/AGENTS.md"; echo "appended  AGENTS.md ticket section"
fi
[ -f "$target/CLAUDE.md" ] || { echo '@AGENTS.md' > "$target/CLAUDE.md"; echo "added     CLAUDE.md"; }

touch "$target/.gitignore"
for line in .ticket-summary.md coverage.out; do
  grep -qxF "$line" "$target/.gitignore" || { echo "$line" >> "$target/.gitignore"; echo "ignored   $line"; }
done

cat <<'MSG'

Next, in this order:
  1. scripts/check.sh: set COVERAGE_MIN to the current coverage, and INTEGRATION_CMD if the repo
     has integration tests. Run ./scripts/check.sh until it passes on main.
  2. AGENTS.md: describe the repo, its layout and its conventions above the ticket section.
  3. GitHub: turn Actions on; install the Claude GitHub App (https://github.com/apps/claude).
  4. Secrets (gh secret set NAME -R owner/repo, in your own terminal):
       CLAUDE_CODE_OAUTH_TOKEN  from `claude setup-token`
       TICKET_BOT_TOKEN         a token that can push and open PRs on this repo
       CODEX_AUTH_JSON or OPENAI_API_KEY, only to run tickets with Codex
  5. Branch protection on main: require a PR and the checks gate and secret-scan.
MSG
