#!/usr/bin/env bash
# shellcheck disable=SC2016  # backticks in the expected bodies are literal markdown
# Offline tests for the local runner's shell functions: no docker, no agent, no network.
#   bash tests/local.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TP_HOME="$TMP/tp-home" GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# A repo with an origin; the kit's files are written, not committed.
kit_files() {
  mkdir -p "$1/scripts" "$1/.claude/skills/tdd" "$1/.claude/skills/before-done" "$1/backlog"
  printf '#!/bin/sh\n' > "$1/scripts/check.sh"; chmod +x "$1/scripts/check.sh"
  echo kit > "$1/AGENTS.md"; echo tdd > "$1/.claude/skills/tdd/SKILL.md"; echo bd > "$1/.claude/skills/before-done/SKILL.md"
  printf 'id: T-1\ntitle: t\nstatus: draft\n' > "$1/backlog/T-1.md"
}
git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/repo" 2>/dev/null
echo app > "$TMP/repo/README.md"
git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -qm init && git -C "$TMP/repo" push -q origin main
kit_files "$TMP/repo"

# --- #23: preflight against the default branch -------------------------------------------------
check "base_missing: uncommitted install lists every kit file" \
  "$(base_missing "$TMP/repo" HEAD | paste -sd, -)" \
  "scripts/check.sh,AGENTS.md,.claude/skills/tdd/SKILL.md,.claude/skills/before-done/SKILL.md"

out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"; st=$?
check "work_ticket: uncommitted install fails" "$st" 1
has   "work_ticket: says the default branch lacks the files" "$out" "main ("
has   "work_ticket: names the gate" "$out" "  - scripts/check.sh"
has   "work_ticket: says to commit and merge" "$out" "Commit them and merge them into main on origin"
check "work_ticket: leaves no run folder behind" "$(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0

# Committed locally but not pushed: origin's main still lacks it.
git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -qm kit
out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"; st=$?
has   "work_ticket: committed but not merged on origin still fails" "$out" "lacks the kit's files"

git -C "$TMP/repo" update-index --chmod=-x scripts/check.sh && git -C "$TMP/repo" commit -qm noexec
git -C "$TMP/repo" push -q origin main
check "base_missing: gate committed without the executable bit" \
  "$(base_missing "$TMP/repo" HEAD)" "scripts/check.sh (not executable: git update-index --chmod=+x)"

git -C "$TMP/repo" update-index --chmod=+x scripts/check.sh && git -C "$TMP/repo" commit -qm exec
git -C "$TMP/repo" push -q origin main
check "base_missing: installed base lacks nothing" "$(base_missing "$TMP/repo" HEAD)" ""
# Past the preflight, the next check (the ticket is not status: ready) stops it before any agent.
out="$(work_ticket claude "$TMP/repo" "$TMP/repo/backlog/T-1.md" 0 2>&1)"
has   "work_ticket: installed base passes the preflight" "$out" "is not status: ready"
case "$out" in *"lacks the kit"*) fail "work_ticket: installed base reports no missing files" ;; *) ok "work_ticket: installed base reports no missing files" ;; esac

# --- #24: PR bodies keep the repo's pull request template --------------------------------------
tr_repo="$TMP/tmpl"; git init -q "$tr_repo"; echo x > "$tr_repo/x"; git -C "$tr_repo" add -A; git -C "$tr_repo" commit -qm x
check "pr_template: none" "$( (set -e; pr_template "$tr_repo" HEAD) )" ""
check "template_at: none, and no failure under set -e" "$( (set -e; template_at "$tr_repo" HEAD; echo survived) )" "survived"
mkdir -p "$tr_repo/docs" "$tr_repo/.github"
echo docs > "$tr_repo/docs/pull_request_template.md"; echo root > "$tr_repo/PULL_REQUEST_TEMPLATE.md"
git -C "$tr_repo" add -A; git -C "$tr_repo" commit -qm t
check "pr_template: the root beats docs/" "$(pr_template "$tr_repo" HEAD)" "PULL_REQUEST_TEMPLATE.md"
echo gh > "$tr_repo/.github/pull_request_template.md"; git -C "$tr_repo" add -A; git -C "$tr_repo" commit -qm t
check "pr_template: .github/ beats the root" "$(pr_template "$tr_repo" HEAD)" ".github/pull_request_template.md"
check "template_at: reads it from the commit" "$(template_at "$tr_repo" HEAD)" "gh"
echo changed > "$tr_repo/.github/pull_request_template.md"
check "template_at: ignores the working tree" "$(template_at "$tr_repo" HEAD)" "gh"

# A built ticket's parts, as work_ticket writes them for a new PR and for the plan PR it updates.
tk="$TMP/T-7.md"
printf 'id: T-7\ntitle: t\n\n## How we will know\n\n## How we'"'"'ll know it worked\n\nOrders list in under 1s.\n\nCloses #7\n' > "$tk"
echo "Added paging." > "$TMP/summary.md"; echo "Complexity: +0" > "$TMP/cx.md"; printf 'ok\n' > "$TMP/gate.log"
built() {  # built <dir> [touched]
  build_parts "$1" "$tk" backlog/T-7.md claude 'Plan: `backlog/plans/T-7/`, reviewed in this PR.' \
    "$TMP/summary.md" "$TMP/cx.md" "${2:-}" "Gate passed (attempt 1)." "$TMP/gate.log"
}
built "$TMP/b1" "api/schema.sql"
want='> [!WARNING]
> Changes risky paths with no reviewed plan; read the code: api/schema.sql

Ticket: `backlog/T-7.md` · agent: claude

Plan: `backlog/plans/T-7/`, reviewed in this PR.

Added paging.

**How we'"'"'ll know it worked** (check after merge):

Orders list in under 1s.

Closes #7

Complexity: +0

Closes #7

---
Gate passed (attempt 1).
Tests that need keys have not run: after review, `local/live.sh <repo> <PR>`.

<details><summary>Gate log (end)</summary>

```
ok
```
</details>'
check "pr_body, built, no template: the runner's own layout" "$( (set -e; pr_body "$TMP/b1" "$TMP/none.md") )" "$want"

cat > "$TMP/tmpl.md" <<'T'
## Summary
<!-- What does this change? -->

## Type of change
- [ ] Bug fix

## Related issues

## How was this tested?
- [ ] Unit tests

```md
## Summary (an example in a fence)
```
<!--
## Summary (in a comment)
-->
## Checklist
- [ ] Docs updated
T
body="$( (set -e; pr_body "$TMP/b1" "$TMP/tmpl.md") )"
missing_line=""; while IFS= read -r l; do case "$body" in *"$l"*) ;; *) missing_line="$l" ;; esac; done < "$TMP/tmpl.md"
check "pr_body, template: every template line kept" "$missing_line" ""
check "pr_body, template: the warning comes first" "$(printf '%s\n' "$body" | head -1)" "> [!WARNING]"
check "pr_body, template: summary under Summary" "$(printf '%s\n' "$body" | grep -A2 '^## Summary$' | sed -n 3p)" "Added paging."
check "pr_body, template: ticket and Closes under Related issues" \
  "$(printf '%s\n' "$body" | sed -n '/^## Related issues/,/^## How/p' | grep -c -e 'Ticket: `backlog/T-7.md`' -e '^Closes #7$')" 2
has   "pr_body, template: gate result under How was this tested" \
  "$(printf '%s\n' "$body" | sed -n '/^## How was this tested/,/^- \[ \] Unit tests/p')" "Gate passed (attempt 1)."
has   "pr_body, template: says tests that need keys have not run" "$body" "Tests that need keys have not run"
has   "pr_body, template: says the boxes are the reviewer's" "$body" "ticks no box in this template"
check "pr_body, template: nothing under Type of change" "$(printf '%s\n' "$body" | sed -n '/^## Type of change/{n;p;}')" "- [ ] Bug fix"
check "pr_body, template: fenced and commented headings untouched" \
  "$(printf '%s\n' "$body" | grep -c '^Added paging.$')" 1
case "$body" in *"## ticket-to-pr"*) fail "pr_body, template: no leftover section when every slot found a heading" ;; *) ok "pr_body, template: no leftover section when every slot found a heading" ;; esac

printf '## Notes\nAnything else?\n' > "$TMP/bare.md"
body="$(pr_body "$TMP/b1" "$TMP/bare.md")"
check "pr_body, template without matching headings: kept at the top" "$(printf '%s\n' "$body" | sed -n 4,5p | paste -sd'|' -)" "## Notes|Anything else?"
has   "pr_body, template without matching headings: the rest under ## ticket-to-pr" \
  "$(printf '%s\n' "$body" | sed -n '/^## ticket-to-pr$/,$p')" "Gate passed (attempt 1)."

# A plan PR's parts, as open_plan_pr writes them.
echo "A plan." > "$TMP/psum.md"
plan_parts "$TMP/p1" "$tk" backlog/T-7.md T-7 "$TMP/psum.md" claude "$(printf 'api/schema.sql\nmigrations/1.sql')"
want='Plan for `backlog/T-7.md` · agent: claude

A plan.

**No code yet.** Read the design discussion and the outline in `backlog/plans/T-7/`.

- To change the plan: comment on it (inline or here), then run the ticket again; the plan is revised.
- To build it: add the `plan-approved` label, then run the ticket again. The code lands on this PR.

Closes #7

Needs review because: api/schema.sql, migrations/1.sql.'
check "pr_body, plan, no template: the runner's own layout" "$(pr_body "$TMP/p1" "")" "$want"
body="$(pr_body "$TMP/p1" "$TMP/tmpl.md")"
has   "pr_body, plan, template: says nothing was verified" \
  "$(printf '%s\n' "$body" | sed -n '/^## How was this tested/,/^- \[ \] Unit tests/p')" "No gate or test has run for this PR yet."
has   "pr_body, plan, template: why it needs review, with the ticket" \
  "$(printf '%s\n' "$body" | sed -n '/^## Related issues/,/^## How/p')" "Needs review because"

# --- extra root certificates for the box (TLS-inspecting networks such as Zscaler) -------------------
FAKE_PEM=$'-----BEGIN CERTIFICATE-----\nMIIBfake\n-----END CERTIFICATE-----'
security() { [ "$*" = "find-certificate -a -c Zscaler Root CA -p" ] && printf '%s\n' "$FAKE_PEM"; }
d="$( (TP_CA_DIR="$TMP/ca1"; ca_dir) 2>/dev/null)"
check "ca_dir: a Zscaler root in the keychain is exported" "$(cat "$TMP/ca1/zscaler-root.crt" 2>/dev/null)" "$FAKE_PEM"
check "ca_dir: prints the folder" "$d" "$TMP/ca1"
security() { return 1; }
( TP_CA_DIR="$TMP/ca2"; ca_dir ) >/dev/null 2>&1
check "ca_dir: no Zscaler root, no folder made" "$([ -e "$TMP/ca2" ] && echo made)" ""
mkdir -p "$TMP/ca3"; security() { printf '%s\n' "$FAKE_PEM"; }
( TP_CA_DIR="$TMP/ca3"; ca_dir ) >/dev/null 2>&1
check "ca_dir: an existing folder is the person's choice, left as is" "$(find "$TMP/ca3" -type f | wc -l | tr -d ' ')" 0
unset -f security
check "ca_id: no certificates" "$(ca_id "$TMP/ca3")" none
check "ca_id: a missing folder" "$(ca_id "$TMP/nope")" none
id1="$(ca_id "$TMP/ca1")"; echo extra > "$TMP/ca1/other.txt"
check "ca_id: only .crt files count" "$(ca_id "$TMP/ca1")" "$id1"
echo "$FAKE_PEM" > "$TMP/ca1/b.crt"
case "$(ca_id "$TMP/ca1")" in none|"$id1") fail "ca_id: changes when a certificate is added" ;; *) ok "ca_id: changes when a certificate is added" ;; esac
build_context "$TMP/ctx" "$TMP/ca1"
check "build_context: the Dockerfile and only the .crt files" "$(cd "$TMP/ctx" && find . -type f | LC_ALL=C sort | paste -sd, -)" "./Dockerfile,./ca/b.crt,./ca/zscaler-root.crt"
build_context "$TMP/ctx2" "$TMP/nope"
check "build_context: no certificates, an empty ca/ for the Dockerfile's COPY" "$([ -d "$TMP/ctx2/ca" ] && find "$TMP/ctx2/ca" -type f | wc -l | tr -d ' ')" 0

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
