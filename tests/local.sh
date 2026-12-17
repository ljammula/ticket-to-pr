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
check "work_ticket: a ticket that is not ready leaves no run folder" "$(find "$TP_HOME/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 0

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
  build_parts "$1" "$tk" backlog/T-7.md claude 'Plan: reviewed before the build.' \
    "$TMP/summary.md" "$TMP/cx.md" "${2:-}" "Gate passed (attempt 1)." "$TMP/gate.log"
}
built "$TMP/b1" "api/schema.sql"
want='> [!WARNING]
> Changes risky paths with no reviewed plan; read the code: api/schema.sql

Ticket: `backlog/T-7.md` · agent: claude

Plan: reviewed before the build.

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
<!-- a hint -->Keep this line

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
missing_line=""; while IFS= read -r l; do case "$body" in *"$l"*) ;; *) missing_line="$l" ;; esac; done < <(sed '/^<!--/,/-->/d' "$TMP/tmpl.md")
check "pr_body, template: every template line outside comments kept" "$missing_line" ""
has   "pr_body, template: text after a comment on its line kept" "$body" "Keep this line"
check "pr_body, template: the template's comments (hints for a person) dropped" "$(printf '%s\n' "$body" | grep -c -e '<!--' -e '-->' -e 'in a comment')" 0
check "pr_body, template: the warning comes first" "$(printf '%s\n' "$body" | head -1)" "> [!WARNING]"
check "pr_body, template: summary under Summary" "$(printf '%s\n' "$body" | grep -A2 '^## Summary$' | sed -n 3p)" "Added paging."
check "pr_body, template: ticket and Closes under Related issues" \
  "$(printf '%s\n' "$body" | sed -n '/^## Related issues/,/^## How/p' | grep -c -e 'Ticket: `backlog/T-7.md`' -e '^Closes #7$')" 2
has   "pr_body, template: gate result under How was this tested" \
  "$(printf '%s\n' "$body" | sed -n '/^## How was this tested/,/^- \[ \] Unit tests/p')" "Gate passed (attempt 1)."
has   "pr_body, template: says tests that need keys have not run" "$body" "Tests that need keys have not run"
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

# --- a built plan stays out of the PR's commit: the run's folder keeps it -----------------------
pk="$TMP/pk"; git init -q "$pk"
mkdir -p "$pk/backlog/plans/T-7" "$pk/.agents/artifacts/t-7"
echo old > "$pk/backlog/plans/T-7/outline.md"; git -C "$pk" add -A; git -C "$pk" commit -qm "T-7: plan"
echo built > "$pk/.agents/artifacts/t-7/outline.md"; echo code > "$pk/main.go"; git -C "$pk" add -A
plan_keep "$pk" T-7 .agents/artifacts/t-7
check "plan_keep: only the code is committed, a plan PR's plan comes off the branch" \
  "$(git -C "$pk" diff --cached --name-status HEAD | paste -sd, -)" "D	backlog/plans/T-7/outline.md,A	main.go"
# The checkout keeps the built plan, gitignored, with your feedback; it is no longer waiting.
co="$TMP/co"; git init -q "$co"; mkdir -p "$co/backlog/plans/T-7"
echo "use paging" > "$co/backlog/plans/T-7/feedback.md"; echo old > "$co/backlog/plans/T-7/outline.md"
check "plan_waiting: a saved plan waits" "$(plan_waiting "$co" T-7 && echo waiting)" waiting
plan_built "$pk" .agents/artifacts/t-7 "$co/backlog/plans/T-7" https://example.com/pr/1
check "plan_built: the plan as built, with your feedback" \
  "$(cat "$co/backlog/plans/T-7/outline.md" "$co/backlog/plans/T-7/feedback.md")" "$(printf 'built\nuse paging')"
check "plan_built: says where the code went" "$(cat "$co/backlog/plans/T-7/built.md")" "Built: https://example.com/pr/1"
check "plan_waiting: a built plan does not wait" "$(plan_waiting "$co" T-7 && echo waiting)" ""
# The build agent had the plan folder: one that leads out of the work tree is not copied or written through.
mkdir -p "$TMP/pb-out"; rm -rf "$pk/.agents/artifacts/t-7"; ln -s "$TMP/pb-out" "$pk/.agents/artifacts/t-7"
plan_built "$pk" .agents/artifacts/t-7 "$co/backlog/plans/T-8" https://example.com/pr/2 2>/dev/null
check "plan_built: a symlinked plan folder gets nothing written through it" "$(find "$TMP/pb-out" -type f | wc -l | tr -d ' ')" 0
check "plan_built: the checkout still records where the code went" "$([ ! -L "$co/backlog/plans/T-8" ] && cat "$co/backlog/plans/T-8/built.md")" "Built: https://example.com/pr/2"
# A symlink the agent put in its plan folder (feedback.md -> a file of this Mac) is not carried out of it.
echo TOPSECRET > "$TMP/pb-secret"; pw="$TMP/pb-work"; rm -rf "$pw"; mkdir -p "$pw/.agents/artifacts/t-9"
echo outline > "$pw/.agents/artifacts/t-9/outline.md"; ln -s "$TMP/pb-secret" "$pw/.agents/artifacts/t-9/feedback.md"
save_plan "$pw" .agents/artifacts/t-9 "$TMP/pb-run" "$co/backlog/plans/T-9"
check "save_plan: the plan's symlinks stay behind" "$(find "$co/backlog/plans/T-9" -type l | wc -l | tr -d ' ') $(cat "$co/backlog/plans/T-9/outline.md")" "0 outline"
plan_built "$pw" .agents/artifacts/t-9 "$co/backlog/plans/T-10" https://example.com/pr/3
check "plan_built: the plan's symlinks stay behind" "$(find "$co/backlog/plans/T-10" -type l | wc -l | tr -d ' ')" 0
ln -s "$TMP/pb-secret" "$co/backlog/plans/T-10/feedback-x.md"
plan_built "$pw" .agents/artifacts/t-9 "$co/backlog/plans/T-10" https://example.com/pr/3
case "$(cat "$co/backlog/plans/T-10/"* 2>/dev/null)" in *TOPSECRET*) fail "plan_built: a symlinked feedback file is not followed" ;; *) ok "plan_built: a symlinked feedback file is not followed" ;; esac
has "plan_note: a plan PR's plan is in its history only" "$(plan_note 12 1)" "earlier commits"
check "plan_note: a reviewed plan" "$(plan_note "" 1)" "Plan: reviewed and approved before the build; on the author's machine, not committed."
check "plan_note: an unreviewed plan" "$(plan_note "" 0)" "Plan: not reviewed (no risky path); on the author's machine, not committed."
# Every plan waits for review unless the ticket says plan: auto (or skip).
pm="$TMP/pm.md"
for c in ":review" "review:review" "auto:auto" "AUTO # build now:auto" "skip:skip" "no:skip" "yes:review" "maybe:review"; do
  v="${c%:*}"; want="${c##*:}"
  if [ -n "$v" ]; then printf -- '---\nid: T-1\nplan: %s\n---\n' "$v" > "$pm"; else printf -- '---\nid: T-1\n---\n' > "$pm"; fi
  check "plan_mode: ${v:-no plan field} is $want" "$(plan_mode "$pm")" "$want"
done
printf '.github/workflows/ticket.yml\nlocal/run.sh\nscripts/check.sh\n' > "$TMP/pf-bad"
printf 'local/run.sh\ntests/local.sh\n' > "$TMP/pf-ok"
pbad="$(plan_protected "$TMP/pf-bad")"
check "plan_protected: names the protected files only" "$pbad" $'.github/workflows/ticket.yml\nscripts/check.sh'
check "plan_protected: a plan with none gives nothing" "$(plan_protected "$TMP/pf-ok")" ""
check "plan_protected: no list gives nothing" "$(plan_protected "$TMP/none")" ""
check "plan_protected_stop: the NOT DONE line" "$(plan_protected_stop T-9 "$pbad" /d)" \
  "NOT DONE T-9: the plan changes protected paths (.github/workflows/ticket.yml, scripts/check.sh): a person makes this change; the plan is in /d"
mkdir -p "$TMP/pw/.agents/artifacts/t-9" "$TMP/pr"; echo plan > "$TMP/pw/.agents/artifacts/t-9/plan.md"; cp "$TMP/pf-bad" "$TMP/pr/plan-files"
save_plan "$TMP/pw" .agents/artifacts/t-9 "$TMP/pr" "$TMP/saved9"
check "save_plan keeps the file list, so --approve can check it" "$(plan_protected "$TMP/saved9/plan-files")" "$pbad"
check "plan_mode: the ticket template waits for review" "$(plan_mode "$ROOT/template/backlog/TEMPLATE.md")" review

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
build_context "$TMP/ctx3" "$TMP/nope"
has "Dockerfile: installs a pinned shellcheck release, so an agent can run what Lint runs" "$(cat "$TMP/ctx3/Dockerfile")" "ARG SHELLCHECK_VERSION=v0."

# --- the short command: repo from the current folder, tickets by id, TP_AGENT ----------------------
sr="$(cd "$TMP" && pwd -P)/short"; git init -q "$sr"; mkdir -p "$sr/backlog" "$sr/scripts" "$sr/sub"
printf '#!/bin/sh\n' > "$sr/scripts/check.sh"; chmod +x "$sr/scripts/check.sh"
for f in T-001-remove-list T-002-add-x T-0021-other; do echo "id: ${f%%-[a-z]*}" > "$sr/backlog/$f.md"; done
echo x > "$sr/notes.md"
check "find_ticket: an id" "$(find_ticket "$sr" T-001)" "$sr/backlog/T-001-remove-list.md"
check "find_ticket: an id in lower case" "$(find_ticket "$sr" t-001)" "$sr/backlog/T-001-remove-list.md"
check "find_ticket: T-002 is not T-0021" "$(find_ticket "$sr" T-002)" "$sr/backlog/T-002-add-x.md"
check "find_ticket: a path from the repo" "$(find_ticket "$sr" backlog/T-002-add-x.md)" "$sr/backlog/T-002-add-x.md"
check "find_ticket: a path from here" "$(cd "$sr/backlog" && find_ticket "$sr" T-001-remove-list.md)" "$sr/backlog/T-001-remove-list.md"
check "find_ticket: a path through a symlinked folder (macOS /var) is the repo's" "$(find_ticket "$sr" "$TMP/short/backlog/T-002-add-x.md")" "$sr/backlog/T-002-add-x.md"
check "find_ticket: unknown id fails" "$(find_ticket "$sr" T-999 >/dev/null 2>&1; echo $?)" 1
has   "find_ticket: says where it looked" "$(find_ticket "$sr" T-999 2>&1)" "no ticket T-999 in $sr/backlog/"
echo "id: T-001" > "$sr/backlog/T-001-again.md"
has   "find_ticket: an id with two files is refused" "$(find_ticket "$sr" T-001 2>&1)" "T-001 matches several tickets"
rm "$sr/backlog/T-001-again.md"

# main, with everything after the argument checks stubbed: what would it work, where, with whom?
stub_main() {  # stub_main <dir to run in> <args...>: prints agent|repo|tickets
  local dir="$1"; shift
  ( cd "$dir" || exit 9
    load_agent() { :; }; agent_check() { :; }; need_docker() { :; }; repo_memory() { :; }; ensure_image() { :; }
    work_ticket() { printf '%s|%s|%s\n' "$1" "$2" "${3#"$2"/}"; }
    gate_only() { printf 'gate|%s\n' "$1"; }
    main "$@" 2>&1 | grep -v 'tickets done' )
}
check "main: repo from the current folder, ticket by id" "$(stub_main "$sr/sub" T-001)" "claude|$sr|backlog/T-001-remove-list.md"
check "main: several ids" "$(stub_main "$sr" T-001 T-002 | wc -l | tr -d ' ')" 2
check "main: TP_AGENT is the default agent" "$(TP_AGENT=copilot stub_main "$sr" T-002)" "copilot|$sr|backlog/T-002-add-x.md"
check "main: --agent beats TP_AGENT" "$(TP_AGENT=copilot stub_main "$sr" --agent codex T-002)" "codex|$sr|backlog/T-002-add-x.md"
check "main: the long form still works" "$(stub_main "$TMP" "$sr" "$sr/backlog/T-002-add-x.md")" "claude|$sr|backlog/T-002-add-x.md"
check "main: --gate-only in the repo" "$(stub_main "$sr/sub" --gate-only)" "gate|$sr"
has   "main: outside a repo, says to cd in" "$(stub_main "$TMP" T-001)" "not in a git repo"
has   "main: an unknown ticket stops before any work" "$(stub_main "$sr" T-001 T-999)" "no ticket T-999"
case "$(stub_main "$sr" T-001 T-999)" in *"claude|"*) fail "main: no ticket worked when one is unknown" ;; *) ok "main: no ticket worked when one is unknown" ;; esac

# --- subcommands: doctor (repo part), update, uninstall --------------------------------------------
dr="$(cd "$TMP" && pwd -P)/doc-repo"; git init -q --bare "$TMP/doc-origin.git"; git init -q "$dr"
printf 'test:\n\ttrue\n' > "$dr/Makefile"; touch "$dr/go.mod"
git -C "$dr" add -A; git -C "$dr" commit -qm init; git -C "$dr" remote add origin "$TMP/doc-origin.git"
git -C "$dr" push -q origin main; git -C "$dr" remote set-head origin -a >/dev/null
"$ROOT/install.sh" --local --commit --review none "$dr" >/dev/null 2>&1
out="$(DOC_FAIL=0; doctor_repo "$dr"; echo "fails=$DOC_FAIL")"
has   "doctor: an install not merged is a blocker" "$out" "❌ main lacks the kit's files"
has   "  and says how to fix it" "$out" "commit the install, open a PR, merge it into main"
has   "doctor: a make gate that does not lint is a warning" "$out" "⚠️  gate runs make test: nothing in it lints"
has   "doctor: current kit files" "$out" "✅ kit files are current"
has   "doctor: one blocker counted" "$out" "fails=1"
git -C "$dr" add -A; git -C "$dr" commit -qm kit; git -C "$dr" push -q origin main
out="$(DOC_FAIL=0; doctor_repo "$dr"; echo "fails=$DOC_FAIL")"
has   "doctor: a merged install passes" "$out" "✅ the install is merged on main"
has   "  with no blocker" "$out" "fails=0"
echo "stale" > "$dr/backlog/TEMPLATE.md"
has   "doctor: stale kit files point to update" "$(doctor_repo "$dr")" "ticket-to-pr update"
nk="$TMP/no-kit"; git init -q "$nk"; echo x > "$nk/a"; git -C "$nk" add -A; git -C "$nk" commit -qm init
out="$(DOC_FAIL=0; doctor_repo "$nk" 2>&1; echo "fails=$DOC_FAIL")"
has   "doctor: a repo with no kit is a blocker" "$out" "fails=1"
# #93: a repo whose tests need services the box does not have.
echo 'services: {db: {image: postgres}}' > "$dr/docker-compose.yml"
has   "doctor: a compose file with none for the box is a warning" "$(doctor_repo "$dr")" "⚠️  docker-compose.yml is here but the box has no .ticket-to-pr/compose.yml"
# #97: which compose.yml and env runs read, and from where.
mkdir -p "$dr/.ticket-to-pr"; echo 'services: {}' > "$dr/.ticket-to-pr/compose.yml"; echo 'DB_URL=postgres://db/app' > "$dr/.ticket-to-pr/env"
out="$(doctor_repo "$dr")"
has   "doctor: a compose.yml not on the default branch is a warning" "$out" "⚠️  .ticket-to-pr/compose.yml is not on origin/main: runs ignore it until it is merged"
has   "  and points to --gate-only to try it" "$out" "ticket-to-pr --gate-only reads the working tree"
has   "doctor: so is an env file" "$out" "⚠️  .ticket-to-pr/env is not on origin/main"
git -C "$dr" add .ticket-to-pr/compose.yml; git -C "$dr" commit -q -m services; git -C "$dr" push -q origin main
out="$(doctor_repo "$dr")"
has   "doctor: a merged compose.yml is read from the default branch" "$out" "✅ .ticket-to-pr/compose.yml: runs read it from origin/main"
case "$out" in *"is here but"*) fail "doctor: no warning once the box has services" ;; *) ok "doctor: no warning once the box has services" ;; esac
case "$out" in *"differs from"*) fail "doctor: no warning for a merged compose.yml left as it is" ;; *) ok "doctor: no warning for a merged compose.yml left as it is" ;; esac
echo 'services: {db: {image: postgres}}' > "$dr/.ticket-to-pr/compose.yml"
has   "doctor: local edits to a merged compose.yml are named as ignored" "$(doctor_repo "$dr")" "⚠️  .ticket-to-pr/compose.yml here differs from origin/main: runs ignore your edits until they are merged"
git -C "$dr" checkout -q -- .ticket-to-pr/compose.yml
git -C "$dr" rm -q .ticket-to-pr/compose.yml; git -C "$dr" commit -q -m unservices; git -C "$dr" push -q origin main
rm -rf "$dr/docker-compose.yml" "$dr/.ticket-to-pr"
sh93="$TMP/sh93"; mkdir -p "$sh93/work"
printf -- '--- FAIL: TestRepo\n    repo_test.go:20: dial tcp 127.0.0.1:5432: connect: connection refused\n' > "$sh93/gate.log"
out="$(services_hint "$sh93/gate.log" "$sh93/work" 2>&1)"
has   "services_hint: a refused connection is named" "$out" "dial tcp 127.0.0.1:5432: connect: connection refused"
has   "services_hint: no services for the box: says to add them" "$out" "list the services the tests need in .ticket-to-pr/compose.yml"
mkdir -p "$sh93/work/.ticket-to-pr"; : > "$sh93/work/.ticket-to-pr/compose.yml"
has   "services_hint: services there: says to use service names" "$(services_hint "$sh93/gate.log" "$sh93/work" 2>&1)" "by its name (db:5432), not localhost"
printf -- '--- FAIL: TestSum\n    sum_test.go:9: got 3, want 4\n' > "$sh93/gate.log"
printf 'docker compose up -d --wait postgres\nmake: docker: No such file or directory\n' > "$sh93/gate.log"
has   "services_hint: a target that starts docker is named" "$(services_hint "$sh93/gate.log" "$sh93/work" 2>&1)" "leave it out of MAKE_TARGETS"
printf -- '--- FAIL: TestSum\n    sum_test.go:9: got 3, want 4\n' > "$sh93/gate.log"
check "services_hint: an ordinary failure gets no hint" "$(services_hint "$sh93/gate.log" "$sh93/work" 2>&1)" ""

# In an agent's sandbox (Codex workspace-write) the runner's socket refuses with "permission denied",
# the keychain reads as empty and GitHub is unreachable: doctor names the sandbox and stops there.
sbx="$TMP/sbx"; mkdir -p "$sbx/.colima/ticket-to-pr"; : > "$sbx/.colima/ticket-to-pr/colima.yaml"; : > "$sbx/.colima/ticket-to-pr/docker.sock"
out="$( (HOME="$sbx"; DOCKER_HOST=""; docker() { echo "permission denied while trying to connect to the docker API at unix://$HOME/.colima/ticket-to-pr/docker.sock" >&2; return 1; }
         DOC_FAIL=0; doctor "" claude; echo "exit=$?") 2>&1)"
has   "doctor: a sandbox is named as the cause" "$out" "❌ this terminal's sandbox blocks ticket-to-pr"
has   "doctor: and says how to get out of it" "$out" "--sandbox danger-full-access"
case "$out" in *"no Claude token"*|*"VM is stopped"*) fail "doctor: no false token or VM finding in a sandbox" ;; *) ok "doctor: no false token or VM finding in a sandbox" ;; esac
has   "doctor: a sandbox blocks a run" "$out" "exit=1"
out="$( (HOME="$sbx"; DOCKER_HOST=""; docker() { return 1; }; DOC_FAIL=0; doctor_sandboxed && echo sandboxed) 2>&1)"
check "doctor: a stopped VM is not a sandbox" "$out" ""

# Dispatch, with the subcommands stubbed: which one, for which repo, with --check?
stub_sub() {  # stub_sub <dir> <args...>
  local dir="$1"; shift
  ( cd "$dir" || exit 9
    # shellcheck disable=SC2329  # called by main as sub_"$sub"
    {
      sub_doctor() { echo "doctor|$1|$2"; }
      sub_update() { echo "update|$1|$3"; }
      sub_uninstall() { echo "uninstall|$1|$3"; }
    }
    main "$@" 2>&1 )
}
check "dispatch: doctor in the repo, TP_AGENT" "$(TP_AGENT=copilot stub_sub "$dr/backlog" doctor)" "doctor|$dr|copilot"
check "dispatch: doctor outside a repo still runs" "$(stub_sub "$TMP" doctor)" "doctor||claude"
check "dispatch: update --check" "$(stub_sub "$dr" update --check)" "update|$dr|1"
check "dispatch: uninstall, repo named" "$(stub_sub "$TMP" uninstall "$dr")" "uninstall|$dr|0"
has   "dispatch: --check alone is refused" "$(stub_sub "$dr" --check T-001)" "--check goes with update, uninstall or prune"
has   "dispatch: doctor takes no ticket" "$(stub_sub "$dr" doctor T-001)" "usage: ticket-to-pr doctor"
for flag in "--agent|a name" "--model|a model name"; do
  out="$(stub_sub "$dr" "${flag%%|*}")"; st=$?
  has   "dispatch: ${flag%%|*} with no value is named" "$out" "error: ${flag%%|*} takes ${flag#*|}"
  check "dispatch: ${flag%%|*} with no value exits 1" "$st" 1
  case "$out" in *unbound*) fail "dispatch: ${flag%%|*} with no value is not an unbound variable" ;; *) ok "dispatch: ${flag%%|*} with no value is not an unbound variable" ;; esac
done

# A plan left waiting is counted apart from a done ticket, and its next steps are the short command.
cr="$(cd "$TMP" && pwd -P)/count-repo"; git init -q "$cr"; mkdir -p "$cr/scripts" "$cr/backlog"
printf '#!/bin/sh\n' > "$cr/scripts/check.sh"; chmod +x "$cr/scripts/check.sh"
for t in T-001-a T-002-b T-003-c; do printf -- '---\nid: %s\n---\n' "${t%-*}" > "$cr/backlog/$t.md"; done
count_run() {  # count_run <exit status per ticket...>: main's summary line and status, with every step stubbed
  local codes="$*"
  ( cd "$cr" || exit 9
    # shellcheck disable=SC2329  # called by main
    {
      load_agent() { :; }; agent_check() { :; }; need_docker() { :; }; repo_memory() { :; }; ensure_image() { :; }
      work_ticket() { local c; c="${codes%% *}"; codes="${codes#* }"; return "$c"; }
    }
    main T-001 T-002 T-003 2>&1; echo "exit=$?" )
}
out="$(count_run 0 2 1)"
has   "count: a waiting plan is not done" "$out" "1 of 3 tickets done, 1 plan waiting"
has   "count: a failed ticket fails the run" "$out" "exit=1"
out="$(count_run 2 2 0)"
has   "count: plans waiting, none failed" "$out" "1 of 3 tickets done, 2 plans waiting"
has   "count: a waiting plan does not fail the run" "$out" "exit=0"
has   "count: no plan, no plan count" "$(count_run 0 0 0)" "3 of 3 tickets done
exit=0"
mkdir -p "$cr/backlog/plans/T-002" "$TMP/pathbin"; printf '#!/bin/sh\n' > "$TMP/pathbin/ticket-to-pr"; chmod +x "$TMP/pathbin/ticket-to-pr"
out="$(cd "$cr/backlog" && PATH="$TMP/pathbin:$PATH" plan_next "$cr/backlog/plans/T-002" "$cr" "$cr/backlog/T-002-b.md" T-002 2>&1)"
has   "plan_next: from the repo, the short command" "$out" "  Build it:        ticket-to-pr --approve T-002"
has   "plan_next: the plan folder from the repo" "$out" "Read and edit the plan: backlog/plans/T-002/"
has   "plan_next: change it" "$out" "  Change it:       write feedback.md there, then ticket-to-pr T-002"
has   "plan_next: coworker" "$out" "  Coworker review: ticket-to-pr --plan-pr T-002   (a draft PR with the plan)"
long="$(printf '%s\n' "$out" | awk 'length > 80')"
check "plan_next: every line fits 80 columns" "$long" ""
out="$(cd "$TMP" && PATH="$TMP/pathbin:$PATH" plan_next "$cr/backlog/plans/T-002" "$cr" "$cr/backlog/T-002-b.md" T-002 2>&1)"
has   "plan_next: outside the repo, the full command" "$out" "Build it:        $ROOT/local/run.sh --approve $cr $cr/backlog/T-002-b.md"
# The real uninstall and update through the command, on this repo.
out="$(cd "$dr" && "$ROOT/local/run.sh" uninstall --check 2>&1)"
has   "uninstall --check through the command" "$out" "would remove scripts/check.sh"
out="$(cd "$dr" && "$ROOT/local/run.sh" update --check 2>&1)"
has   "update --check through the command reports the stale file" "$out" "stale     backlog/TEMPLATE.md"
# prune: old run folders go, new ones stay.
pr="$TMP/prune-home"; mkdir -p "$pr/runs/old-a/work" "$pr/runs/new-b"
touch "$pr/runs/old-a/work/ro"; chmod 444 "$pr/runs/old-a/work/ro"; chmod 555 "$pr/runs/old-a/work"
touch -t 202001010000 "$pr/runs/old-a"
out="$(TP_HOME="$pr" "$ROOT/local/run.sh" prune --days 7 --check 2>&1)"
has   "prune --check lists the old run" "$out" "old-a"
check "prune --check removes nothing" "$(find "$pr/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 2
for bad in "" "--days abc" "--days 0"; do
  # shellcheck disable=SC2086
  out="$(TP_HOME="$pr" "$ROOT/local/run.sh" prune $bad 2>&1)"; rc=$?
  has   "prune '$bad' is a usage error" "$out" "usage: ticket-to-pr prune --days N"
  check "prune '$bad' fails and removes nothing" "$rc $(find "$pr/runs" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" "1 2"
done
out="$(TP_HOME="$pr" "$ROOT/local/run.sh" prune --days 7 2>&1)"
has   "prune says what it removed" "$out" "old-a"
check "prune removes the old run, keeps the new" "$(ls "$pr/runs")" "new-b"
out="$(TP_HOME="$TMP/no-such-home" "$ROOT/local/run.sh" prune --days 7 2>&1)"
has   "prune with no runs folder" "$out" "nothing to remove"

# --- the local kit in a run: kit_in, kit_out, and what a run commits ---------------------------
lr="$(cd "$TMP" && pwd -P)/lk-repo"; git init -q "$lr"
printf '# Team rules\n' > "$lr/AGENTS.md"; printf 'test:\n\ttrue\n' > "$lr/Makefile"; touch "$lr/go.mod"
git -C "$lr" add -A; git -C "$lr" commit -qm init
"$ROOT/install.sh" --local --review none "$lr" >/dev/null 2>&1
printf 'services: {}\n' > "$lr/.ticket-to-pr/compose.yml"
kit="$(kit_dir "$lr")"
check "kit_dir finds the local kit" "$kit" "$lr/.ticket-to-pr/kit"
check "kit_missing: a fresh local kit lacks nothing" "$(kit_missing "$kit")" ""
lw="$TMP/lk-work"; git clone -q "$lr" "$lw"; lb="$(git -C "$lw" rev-parse HEAD)"
kit_in "$kit" "$lr" "$lw" "$lb"
check "kit_in: the gate is in the clone, executable" "$([ -x "$lw/scripts/check.sh" ] && echo yes)" "yes"
agents="$(cat "$lw/AGENTS.md")"
has   "kit_in: AGENTS.md keeps the team's rules" "$agents" "# Team rules"
has   "  and adds the kit's block" "$agents" "ticket-to-pr:begin"
check "kit_in: the runner settings come along" "$(cat "$lw/.ticket-to-pr/compose.yml")" "services: {}"
kit_out "$kit" "$lw" "$lb"
check "kit_out: the tracked AGENTS.md is back as it was" "$(git -C "$lw" status --porcelain)" ""
# As a run does: the agent's change (and an edit to the kit's gate), kit_out, the guard stages and
# saves the tree, kit_in for the gate, then the commit is that saved tree.
kit_in "$kit" "$lr" "$lw" "$lb"
echo "package x" > "$lw/x.go"; echo 'exit 0  # weakened' > "$lw/scripts/check.sh"
kit_out "$kit" "$lw" "$lb"
git -C "$lw" add -A
check "the guard stages only the change, never the kit" "$(git -C "$lw" diff --cached --name-only)" "x.go"
lt="$(git -C "$lw" write-tree)"; git -C "$lw" reset -q
kit_in "$kit" "$lr" "$lw" "$lb"
has   "kit_in before the gate: the kit's gate, not the agent's copy" "$(cat "$lw/scripts/check.sh")" "MAKE_TARGETS="
git -C "$lw" read-tree "$lt"; git -C "$lw" -c user.name=t -c user.email=t@t commit -qm change
check "the commit carries only the change" "$(git -C "$lw" show --name-only --format= HEAD)" "x.go"
# An agent's symlinks cannot aim the host's copy outside the work tree.
victim="$TMP/victim"; echo mine > "$victim"; mkdir -p "$TMP/victim-dir"
rm -rf "$lw/scripts" "$lw/.claude"; mkdir -p "$lw/scripts"
ln -s "$victim" "$lw/scripts/check.sh"; ln -s "$TMP/victim-dir" "$lw/.claude"; ln -sf "$victim" "$lw/.ticket-to-pr/compose.yml"
kit_in "$kit" "$lr" "$lw" "$lb"
check "kit_in: a symlinked gate does not write through" "$(cat "$victim")" "mine"
check "kit_in: a symlinked folder does not write through" "$(find "$TMP/victim-dir" -type f | wc -l | tr -d ' ')" "0"
check "kit_in: the gate is a real file again" "$([ -f "$lw/scripts/check.sh" ] && [ ! -L "$lw/scripts/check.sh" ] && echo yes)" "yes"
check "kit_in: the skills are in a real folder" "$([ -d "$lw/.claude" ] && [ ! -L "$lw/.claude" ] && echo yes)" "yes"
gc="$TMP/lk-copy"; mkdir -p "$gc"; kit_copy "$kit" "$gc"
check "kit_copy: the gate-only copy gets the gate" "$([ -x "$gc/scripts/check.sh" ] && echo yes)" "yes"
check "kit_copy: not the agent's notes" "$([ -e "$gc/AGENTS.md" ] && echo there)" ""
# The preflight takes the local kit over the base branch, and a broken one stops the run.
lo="$TMP/lk-origin.git"; git init -q --bare "$lo"; git -C "$lr" remote add origin "$lo"; git -C "$lr" push -q origin main; git -C "$lr" remote set-head origin -a >/dev/null
mkdir -p "$lr/backlog"; echo "status: ready" > "$lr/backlog/T-1.md"
out="$(work_ticket claude "$lr" "$lr/backlog/T-1.md" 0 2>&1)"
case "$out" in *"lacks"*) fail "preflight: a local kit passes, though main has no kit" ;; *) ok "preflight: a local kit passes, though main has no kit" ;; esac
chmod -x "$kit/scripts/check.sh"
has   "preflight: a broken local kit stops the run" "$(work_ticket claude "$lr" "$lr/backlog/T-1.md" 0 2>&1)" "the local kit in $kit lacks:"
chmod +x "$kit/scripts/check.sh"
out="$(DOC_FAIL=0; doctor_repo "$lr"; echo "fails=$DOC_FAIL")"
has   "doctor: a local kit is reported" "$out" "✅ local kit in .ticket-to-pr/kit"
has   "doctor: its gate's lint is checked" "$out" "gate runs make test: nothing in it lints"
has   "doctor: no blocker" "$out" "fails=0"
ex="$(git -C "$lr" rev-parse --git-path info/exclude)"; case "$ex" in /*) ;; *) ex="$lr/$ex" ;; esac
: > "$ex"
has   "doctor: a local kit git could commit is a blocker" "$(doctor_repo "$lr")" "❌ .ticket-to-pr/kit is not ignored"

# Review findings: a repo that tracks kit folders as symlinks, and an AGENTS.md that is a symlink.
sr2="$(cd "$TMP" && pwd -P)/lk-sym"; git init -q "$sr2"; mkdir -p "$sr2/.agents" "$sr2/documentation"
echo "keep" > "$sr2/.agents/notes.md"; echo "doc" > "$sr2/documentation/a.md"
ln -s .agents "$sr2/.claude"; ln -s documentation "$sr2/docs"
printf '# Team rules via CLAUDE.md\n' > "$sr2/CLAUDE.md"; ln -s CLAUDE.md "$sr2/AGENTS.md"
printf 'test:\n\ttrue\n' > "$sr2/Makefile"; touch "$sr2/go.mod"; git -C "$sr2" add -A; git -C "$sr2" commit -qm init
"$ROOT/install.sh" --local --review none "$sr2" >/dev/null 2>&1
k2="$(kit_dir "$sr2")"; w2="$TMP/lk-sym-work"; git clone -q "$sr2" "$w2"; b2="$(git -C "$w2" rev-parse HEAD)"
kit_in "$k2" "$sr2" "$w2" "$b2"
check "symlinked folders: the skill is there for the agent" "$([ -f "$w2/.claude/skills/tdd/SKILL.md" ] && echo yes)" "yes"
a2="$(cat "$w2/AGENTS.md")"
has   "AGENTS.md symlink: the agent gets the repo's rules it points to" "$a2" "# Team rules via CLAUDE.md"
check "AGENTS.md symlink: no stub heading in the middle" "$(grep -c '^# AGENTS.md$' "$w2/AGENTS.md")" "0"
echo "package x" > "$w2/x.go"
kit_out "$k2" "$w2" "$b2"
check "symlinked folders: kit_out puts the symlinks back" "$(readlink "$w2/.claude")|$(readlink "$w2/docs")|$(readlink "$w2/AGENTS.md")" ".agents|documentation|CLAUDE.md"
git -C "$w2" add -A
check "symlinked folders: the guard stages only the change" "$(git -C "$w2" diff --cached --name-status)" "A	x.go"
check "the guard protects GNUmakefile and makefile" "$(printf 'GNUmakefile\nmakefile\nsrc/Makefile.go\n' | grep -E "$PROTECTED")" "GNUmakefile
makefile"

# --- a push URL different from the fetch URL is kept in the run's clone (proved live on swiftwren) --
if grep -q 'remote set-url --push origin "$push_url"' "$ROOT/local/run.sh"; then ok "run.sh keeps the checkout's push URL"
else fail "run.sh keeps the checkout's push URL"; fi

# --- the skip-marker check reads code, not docs or plans (a plan may quote "no t.Skip") ----------
gw="$TMP/guardskip"; git init -q "$gw"; echo 'package x' > "$gw/x.go"; git -C "$gw" add -A
git -C "$gw" commit -q --message base
gb="$(git -C "$gw" rev-parse HEAD)"
mkdir -p "$gw/.agents/artifacts/t-1"; printf -- '- Repo rules: no `t.Skip`; it.skip( is banned\n' > "$gw/.agents/artifacts/t-1/plan.md"
printf 'package x\n\nfunc Y() {}\n' >> "$gw/x.go"
out="$( (guard "$gw" "$gb" .agents/artifacts/t-1) 2>&1 )"; st=$?
check "guard: a plan quoting t.Skip is not a skipped test" "$st" 0
git -C "$gw" reset -q
printf 'package x\n\nimport "testing"\n\nfunc TestY(t *testing.T) { t.Skip("later") }\n' > "$gw/x_test.go"
out="$( (guard "$gw" "$gb" .agents/artifacts/t-1) 2>&1 )"; st=$?
check "guard: a real t.Skip in a test is still refused" "$st" 1
has   "guard: and says why" "$out" "skipped or focused test"
# More skip forms: Go benchmarks, testify suites, JS table tests. pytest.skip( is a runtime skip: allowed.
guard_line() { # <file> <line>: the guard's status for one added line
  git -C "$gw" reset -q; git -C "$gw" checkout -q -- . ; git -C "$gw" clean -fdq -e .agents
  printf '%s\n' "$2" > "$gw/$1"; (guard "$gw" "$gb" .agents/artifacts/t-1) >/dev/null 2>&1; echo $?
}
for c in 'x_test.go|b.Skip("x")' 'x_test.go|s.T().Skip("x")' 'x.test.js|it.skip.each([1])("a", () => {})' 'x.test.js|test.skip.each([1])("a", () => {})'; do
  check "guard: ${c#*|} is refused" "$(guard_line "${c%%|*}" "${c#*|}")" 1
done
check "guard: pytest.skip( is a runtime skip, allowed" "$(guard_line x_test.py 'pytest.skip("x")')" 0
for f in notes.md notes.txt notes.rst; do
  check "guard: b.Skip quoted in $f is ignored" "$(guard_line "$f" 'no b.Skip, no it.skip.each([1])')" 0
done
check "ticket.yml's gate runs local/lib/guard.sh, not a copy of its patterns" \
  "$(grep -c 'local/lib/guard.sh' "$ROOT/.github/workflows/ticket.yml") $(grep -cE 'SKIP_ADDED|PROTECTED:' "$ROOT/.github/workflows/ticket.yml")" "1 0"

# --- a lost executable bit is named by the guard, not found later as "Permission denied" -----------
gx="$TMP/guardmode"; git init -q "$gx"; git -C "$gx" config core.fileMode true
printf '#!/bin/sh\n' > "$gx/run.sh"; cp "$gx/run.sh" "$gx/other.sh"; chmod 755 "$gx/run.sh" "$gx/other.sh"
git -C "$gx" add -A; git -C "$gx" commit -q --message base; gxb="$(git -C "$gx" rev-parse HEAD)"
chmod 644 "$gx/run.sh"; echo 'echo hi' >> "$gx/run.sh"
out="$( (guard "$gx" "$gxb") 2>&1 )"; st=$?
check "guard: 100755 to 100644 is refused" "$st" 1
has   "guard: and names the file" "$out" "dropped the executable bit: run.sh"
git -C "$gx" reset -q
out="$(keep_exec "$gx" "$gxb" 2>&1)"
has   "keep_exec: names the file it fixed" "$out" "kept the executable bit on run.sh"
check "keep_exec: run.sh is executable again" "$([ -x "$gx/run.sh" ] && echo yes)" yes
check "keep_exec: then the guard passes" "$( (guard "$gx" "$gxb") >/dev/null 2>&1; echo $?)" 0
git -C "$gx" reset -q; git -C "$gx" checkout -q -- .
printf '#!/bin/sh\n' > "$gx/new.sh"; chmod 755 "$gx/new.sh"; echo 'echo hi' >> "$gx/other.sh"
out="$( (guard "$gx" "$gxb") 2>&1 )"; st=$?
check "guard: a new executable and an unchanged one pass" "$st" 0

# --- private Go modules: fetched on this Mac, loaded into the box's cache (no credential in the box) ----
gm="$TMP/gm"; mkdir -p "$gm/work" "$gm/cache/cache/download/example.com/priv/@v" "$gm/run"
printf 'module example.com/app\n' > "$gm/work/go.mod"
for x in info mod zip; do echo "$x" > "$gm/cache/cache/download/example.com/priv/@v/v1.0.0.$x"; done
mkdir -p "$gm/cache/cache/download/github.com/!old/dep/@v"; echo mod > "$gm/cache/cache/download/github.com/!old/dep/@v/v0.9.0.mod"
GP=""; GO_FAIL=0
go() {
  case "$*" in
    "env GOPRIVATE") echo "$GP" ;;
    "env GOMODCACHE") echo "$gm/cache" ;;
    "mod download -json")
      d="$gm/cache/cache/download/example.com/priv/@v"
      if [ "$GO_FAIL" = 1 ]; then printf '{"Path":"example.com/priv","Version":"v1.0.0","Error":"terminal prompts disabled"}\n'; return 1; fi
      printf '{"Path":"example.com/priv","Version":"v1.0.0","Info":"%s","GoMod":"%s","Zip":"%s"}\n' "$d/v1.0.0.info" "$d/v1.0.0.mod" "$d/v1.0.0.zip"
      printf '{"Path":"example.com/other","Version":"v2.0.0","GoMod":"/etc/hosts"}\n' ;;
    # #88: an older version in the graph (its go.mod is in the cache), one this Mac never read, and go itself
    "mod graph") printf '%s\n' 'example.com/app example.com/priv@v1.0.0' 'example.com/priv@v1.0.0 github.com/Old/dep@v0.9.0' \
      'example.com/priv@v1.0.0 example.com/unread@v0.1.0' 'example.com/app go@1.22' ;;
  esac
}
box() { echo "box $*" >> "$gm/box.log"; find "$2/$GOMOD_DIR" -type f | sed "s#^$2/##" | sort > "$gm/seen"; }
gomod_load "$gm/work" "$gm/run" bridge tp-gomod-1 2>/dev/null; st=$?
check "gomod_load: no GOPRIVATE, no box" "$st,$([ -f "$gm/box.log" ] && echo box)" "0,"
GP='example.com/*'
gomod_load "$gm/work" "$gm/run" bridge tp-gomod-1 2>/dev/null; st=$?
check "gomod_load: the box sees the module's files and the graph's older go.mod files in the proxy layout, nothing from outside the cache" \
  "$(paste -sd, - < "$gm/seen")" ".ticket-gomod/example.com/priv/@v/v1.0.0.info,.ticket-gomod/example.com/priv/@v/v1.0.0.mod,.ticket-gomod/example.com/priv/@v/v1.0.0.zip,.ticket-gomod/github.com/!old/dep/@v/v0.9.0.mod"
check "gomod_load: the box reads only the copied files, with GOPRIVATE kept off the sum database" "$(cat "$gm/box.log")" \
  "box tp-gomod-1 $gm/work $gm/run/gomod-home bridge 600 -e GOPROXY=file:///work/.ticket-gomod -e GONOSUMDB=example.com/* -e GOTOOLCHAIN=local -- go mod download"
check "gomod_load: the copy is gone before the agent runs" "$st,$([ -e "$gm/work/.ticket-gomod" ] && echo left)" "0,"
GO_FAIL=1
out="$(gomod_load "$gm/work" "$gm/run" bridge tp-gomod-1 2>&1)"; st=$?
check "gomod_load: a failed download stops the run" "$st" 1
has   "gomod_load: and names the module" "$out" "example.com/priv@v1.0.0: terminal prompts disabled"
mkdir -p "$gm/work/.ticket-gomod/x"; GO_FAIL=0
# shellcheck disable=SC2032,SC2329  # a stub for this one call, not for find
cp() { return 1; }
gomod_load "$gm/work" "$gm/run" bridge tp-gomod-1 >/dev/null 2>&1; st=$?; unset -f cp
check "gomod_load: a failed copy stops the run and leaves no copy in the clone" "$st,$([ -e "$gm/work/.ticket-gomod" ] && echo left)" "1,"
unset -f go box

# services_up: a failed start is tried once more and shows the services' logs (#106).
sv="$TMP/sv"; mkdir -p "$sv"; : > "$sv/count"
cat > "$sv/docker" <<'EOF'
#!/bin/sh
echo "$*" >> "$SV/calls"
case "$*" in
  *" up -d --wait") echo x >> "$SV/count"; n=$(wc -l < "$SV/count" | tr -d ' ')
    echo "image platform (linux/amd64) does not match the host platform (linux/arm64/v8)"
    if [ "$n" -le "$SV_FAILS" ]; then echo "container p-migrate-1 exited (1)"; exit 1; fi ;;
  *" logs "*) echo "migrate-1  | dial tcp db:5432: connect: connection refused" ;;
esac
EOF
chmod +x "$sv/docker"
out="$(SV="$sv" SV_FAILS=1 PATH="$sv:$PATH" services_up c.yml p 2>"$sv/err")"; st=$?
check "services_up: a start that fails once is tried again" "$st $out" "0 p_default"
has   "  shows why the first one failed" "$(cat "$sv/err")" "connect: connection refused"
has   "  shows compose's platform warning" "$(cat "$sv/err")" "does not match the host platform"
: > "$sv/count"
out="$(SV="$sv" SV_FAILS=2 PATH="$sv:$PATH" services_up c.yml p 2>"$sv/err")"; st=$?
check "services_up: two failed starts fail" "$st" 1
has   "  and say which container" "$(cat "$sv/err")" "p-migrate-1 exited (1)"
has   "  and remove what they started" "$(cat "$sv/calls" 2>/dev/null)" "down -v"

# repo_cache: one volume per repo, stable for the same repo, and a name docker accepts.
mkdir -p "$TMP/rc/a b" "$TMP/rc/c"
rc1="$(BOX_CACHE=; repo_cache "$TMP/rc/a b"; echo "$BOX_CACHE")"; rc2="$(BOX_CACHE=; repo_cache "$TMP/rc/a b/"; echo "$BOX_CACHE")"
rc3="$(BOX_CACHE=; repo_cache "$TMP/rc/c"; echo "$BOX_CACHE")"
check "repo_cache: the same repo, the same volume" "$rc1" "$rc2"
case "$rc1" in "$rc3") fail "repo_cache: two repos, two volumes" ;; *) ok "repo_cache: two repos, two volumes" ;; esac
case "$rc1" in tp-cache-a-b-[0-9a-f]*) ok "repo_cache: a name docker accepts" ;; *) fail "repo_cache: a name docker accepts ($rc1)" ;; esac
# A 64-bit hash of the path, not a 32-bit cksum (review found two paths with one cksum).
mkdir -p "$TMP/rc/c"; ln -sfn "$TMP/rc/c" "$TMP/rc/c-link"
check "repo_cache: 16 hex digits of the path's hash" "$(printf '%s' "$rc3" | grep -cE -- '-[0-9a-f]{16}$')" 1
check "repo_cache: a symlink to the repo, the same volume" "$(BOX_CACHE=; repo_cache "$TMP/rc/c-link"; echo "$BOX_CACHE")" "$rc3"
case "$(BOX_CACHE=; repo_cache "$TMP/rc/c" tp-live-cache; echo "$BOX_CACHE")" in tp-live-cache-c-*) ok "repo_cache: live.sh's volume is per repo too" ;; *) fail "repo_cache: live.sh's volume is per repo too" ;; esac

# repo_memory: TP_BOX_MEMORY gets the same size check as the memory file (a fake docker on PATH: an 8 GB VM)
mm="$TMP/mem"; mkdir -p "$mm" "$TMP/fake8g"
printf '#!/bin/sh\necho %s\n' $((8 * 1073741824)) > "$TMP/fake8g/docker"; chmod +x "$TMP/fake8g/docker"
# shellcheck disable=SC2030  # the fake docker is on PATH for this subshell only
out="$( PATH="$TMP/fake8g:$PATH"; TP_BOX_MEMORY=512m; BOX_MEMORY=512m; repo_memory "$mm" 2>&1 )"; st=$?
has   "repo_memory: TP_BOX_MEMORY=512m is refused by name" "$out" "TP_BOX_MEMORY must be a size in GB such as 6g"
case "$out" in *"too great"*) fail "repo_memory: no bash arithmetic error" ;; *) ok "repo_memory: no bash arithmetic error" ;; esac
check "repo_memory: and stops" "$st" 1
# shellcheck disable=SC2031  # PATH is set again inside this subshell
out="$( PATH="$TMP/fake8g:$PATH"; TP_BOX_MEMORY=6g; BOX_MEMORY=6g; repo_memory "$mm" 2>&1 && echo "ok $BOX_MEMORY" )"
check "repo_memory: TP_BOX_MEMORY=6g is accepted" "$out" "ok 6g"
# --- T-110: the gate on the base, before the first agent (main, with a fake docker on PATH) -------
# shellcheck source=/dev/null  # not followed: the other tests would then trip on its variables
. "$ROOT/local/lib/box.sh"   # an earlier test unset the real box
bg="$TMP/bg"; mkdir -p "$bg/bin" "$bg/ca"
git init -q --bare "$bg/origin.git"; git clone -q "$bg/origin.git" "$bg/repo" 2>/dev/null
echo app > "$bg/repo/README.md"; kit_files "$bg/repo"
git -C "$bg/repo" add -A && git -C "$bg/repo" commit -qm init && git -C "$bg/repo" push -q origin main
cat > "$bg/bin/docker" <<'EOS'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$*" in
  "info --format"*) echo 8589934592 ;;
  "image inspect -f {{.Id}}"*) echo "${FAKE_ID:-sha256:one}" ;;
  "image inspect"*) echo none ;;
  *check.sh*) exit "${GATE_EXIT:-0}" ;;
esac
EOS
chmod +x "$bg/bin/docker"
# bg_main <gate exit> [main args]: the real main, a ticket that is not ready, a fake docker
# shellcheck disable=SC2030,SC2031  # the fake docker is on PATH in these subshells only
bg_main() {
  local gate="$1"; shift
  ( PATH="$bg/bin:$PATH"; export FAKE_LOG="$bg/log" GATE_EXIT="$gate" TP_CA_DIR="$bg/ca" CLAUDE_CODE_OAUTH_TOKEN=x
    main "$@" 2>&1 )
}
bg_gates() { grep -c 'check.sh' "$bg/log" 2>/dev/null || true; }
bg_marks() { find "$TP_HOME/base-gate" -type f 2>/dev/null | wc -l | tr -d ' '; }

: > "$bg/log"; out="$(bg_main 1 --agent claude --no-pr "$bg/repo" backlog/T-1.md)"; st=$?
check "base gate fails: the run exits 1" "$st" 1
has   "base gate fails: one line says so, not a ticket" "$out" "BASE GATE FAILED"
has   "base gate fails: and names the log" "$out" "gate.log"
case "$out" in *"== "*) fail "base gate fails: no ticket starts" ;; *) ok "base gate fails: no ticket starts" ;; esac
check "base gate fails: the gate ran once" "$(bg_gates)" 1
check "base gate fails: nothing is remembered" "$(bg_marks)" 0

: > "$bg/log"; out="$(bg_main 0 --agent claude --no-pr "$bg/repo" backlog/T-1.md)"
has   "base gate passes: the ticket runs" "$out" "== "
check "base gate passes: the gate ran once" "$(bg_gates)" 1
check "base gate passes: the pass is remembered" "$(bg_marks)" 1

: > "$bg/log"; out="$(bg_main 1 --agent claude --no-pr "$bg/repo" backlog/T-1.md)"
has   "remembered pass: says it skipped" "$out" "base gate: passed on"
has   "remembered pass: the ticket runs" "$out" "== "
check "remembered pass: the gate is not run again" "$(bg_gates)" 0

: > "$bg/log"; out="$(FAKE_ID=sha256:two bg_main 1 --agent claude --no-pr "$bg/repo" backlog/T-1.md)"
check "a different image runs the gate again" "$(bg_gates)" 1
echo more >> "$bg/repo/README.md"; git -C "$bg/repo" commit -qam more && git -C "$bg/repo" push -q origin main
: > "$bg/log"; bg_main 0 --agent claude --no-pr "$bg/repo" backlog/T-1.md >/dev/null
check "a new commit runs the gate again" "$(bg_gates)" 1

rm -rf "$TP_HOME/base-gate"; : > "$bg/log"
bg_main 0 --gate-only "$bg/repo" >/dev/null
check "--gate-only: runs the gate once and keeps no mark" "$(bg_gates),$(bg_marks)" "1,0"

# --- #85: copilot signs in with a GitHub App user token, kept and refreshed in the keychain -----------
cp_t="$TMP/copilot"; mkdir -p "$cp_t"
# cp_check <keychain lines NAME=value> <refresh reply> <repos reply> [fn]: fn (default agent_check)
# with a fake keychain and GitHub; prints the token it settled on. The fake curl logs its arguments
# and stdin; the fake security stores what -i is told to add, unless CP_LOCKED is set.
# shellcheck disable=SC2329  # the fakes are called by the sourced agent file
cp_check() (
  printf '%s\n' "$1" > "$cp_t/kc"; : > "$cp_t/curl"
  local refresh="$2" repos="$3" fn="${4:-agent_check}"
  keychain() { sed -n "s/^$1=//p" "$cp_t/kc" | tail -1 | grep .; }
  security() {
    local line; line="$(cat)"
    [ -n "${CP_LOCKED:-}" ] || printf '%s\n' "$line" | sed -n 's/.* -a \([A-Z_]*\) -w \(.*\)$/\1=\2/p' >> "$cp_t/kc"
  }
  curl() {
    printf 'args: %s\nstdin: %s\n' "$*" "$(cat)" >> "$cp_t/curl"
    case "$*" in *access_token*|*device/code*) printf '%s' "$refresh" ;; *user/repos*) [ "$repos" != FAIL ] || return 22; [ "$repos" != TLS ] || return 60; printf '%s' "$repos" ;; esac
  }
  unset COPILOT_GITHUB_TOKEN
  # shellcheck source=local/agents/copilot.sh
  . "$ROOT/local/agents/copilot.sh"
  "$fn" && echo "token=$COPILOT_GITHUB_TOKEN"
) 2>&1
app_kc="COPILOT_APP_CLIENT_ID=Iv1
COPILOT_APP_REFRESH_TOKEN=ghr_old"
fresh='{"access_token":"ghu_new","refresh_token":"ghr_new","expires_in":28800}'
out="$(cp_check "$app_kc" "$fresh" '[]')"
check "copilot app: a run uses the refreshed token" "$out" "token=ghu_new"
has   "copilot app: the new refresh token is kept" "$(cat "$cp_t/kc")" "COPILOT_APP_REFRESH_TOKEN=ghr_new"
has   "copilot app: the new token is kept with its expiry" "$(cat "$cp_t/kc")" ":ghu_new"
has   "copilot app: the old refresh token goes on stdin" "$(grep '^stdin:' "$cp_t/curl")" "refresh_token=ghr_old"
check "copilot app: no token in curl's arguments" "$(grep '^args:' "$cp_t/curl" | grep -c -e ghr_ -e ghu_)" 0
out="$(cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) + 5 * 3600 )):ghu_kept" "$fresh" '[]')"
check "copilot app: a token with 4 hours left is reused, not refreshed (a refresh would cut off a run using it)" \
  "$out,$(grep -c access_token "$cp_t/curl")" "token=ghu_kept,0"
out="$(cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) + 3 * 3600 )):ghu_kept" "$fresh" '[]')"
check "copilot app: a token near its expiry is refreshed" "$out" "token=ghu_new"
out="$(TP_CHECK_ONLY=1 cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) + 3600 )):ghu_kept" "$fresh" '[]')"
check "copilot app: doctor reuses a token that has not expired, so it cuts off no run" \
  "$out,$(grep -c access_token "$cp_t/curl")" "token=ghu_kept,0"
out="$(TP_CHECK_ONLY=1 cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) - 60 )):ghu_kept" "$fresh" '[]')"
check "copilot app: doctor renews an expired one" "$out" "token=ghu_new"
check "  and leaves no lock behind" "$(ls -d "$TP_HOME/copilot-token.lock" 2>/dev/null)" ""
cp_two_tickets() {
  agent_check || return 1
  printf 'COPILOT_APP_TOKEN=%s:ghu_kept\n' "$(( $(date +%s) + 3600 ))" >> "$cp_t/kc"
  agent_prepare "$TMP" "$TMP"
}
out="$(cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) + 5 * 3600 )):ghu_kept" "$fresh" '[]' cp_two_tickets)"
check "copilot app: a later ticket in the batch renews a token that could not last it" "$out" "token=ghu_new"
out="$(cp_check "$app_kc
COPILOT_APP_TOKEN=$(( $(date +%s) + 5 * 3600 )):ghu_kept" "$fresh" FAIL)"
has   "copilot app: a revoked kept token asks to sign in again, not for a new token" "$out" "sign in again: ticket-to-pr login --agent copilot"
out="$(cp_check "$app_kc" '{"error":"bad_refresh_token"}' '[]')"
has   "copilot app: a refused refresh names GitHub's reason and the login" "$out" "(bad_refresh_token): ticket-to-pr login --agent copilot Iv1"
check "  and keeps nothing" "$(grep -c -e ghr_new -e ghu_ "$cp_t/kc")" 0
check "  and leaves no lock for the next run to wait on" "$(ls -d "$TP_HOME/copilot-token.lock" 2>/dev/null)" ""
out="$(cp_check "$app_kc" '{"access_token":"ghu_new","refresh_token":"ghr_x\ndelete-keychain"}' '[]')"
has   "copilot app: a refresh token of the wrong shape is not written to the keychain" "$out" "ticket-to-pr login --agent copilot Iv1"
check "  (nothing written)" "$(grep -c delete-keychain "$cp_t/kc")" 0
out="$(CP_LOCKED=1 cp_check "$app_kc" "$fresh" '[]')"
has   "copilot app: a keychain write that did not stick stops the run" "$out" "could not save the new Copilot refresh token"
out="$(cp_check "$app_kc" "$fresh" '[{"name":"secret"}]')"
has   "copilot app: an app that sees private repos is refused" "$out" "can see private repos"
out="$(cp_check "COPILOT_GITHUB_TOKEN=gho_x" '' '[]')"
has   "copilot: an OAuth token (gh, copilot login) is still refused" "$out" "must be a GitHub App user token"
out="$(cp_check "COPILOT_GITHUB_TOKEN=github_pat_x
$app_kc" '' '[]')"
check "copilot: a stored fine-grained token wins, no refresh" "$out,$(grep -c access_token "$cp_t/curl")" "token=github_pat_x,0"
out="$(cp_check "" '' '[]')"
has   "copilot: no sign-in names both ways" "$out" "ticket-to-pr login --agent copilot <client id"
cp_login() { agent_login "$CP_ID"; }
out="$(CP_ID='Iv1.8a61f9b3a7aba766' cp_check "" '{"error":"device_flow_disabled"}' '[]' cp_login)"
has   "copilot login: an older client id with a dot is accepted, GitHub's answer shown" "$out" "refused client id Iv1.8a61f9b3a7aba766 (device_flow_disabled)"
out="$(CP_ID='Iv1 -w x' cp_check "" '' '[]' cp_login)"
has   "copilot login: a client id with spaces is refused before any call" "$out,$(wc -l < "$cp_t/curl" | tr -d ' ')" "letters, digits and dots"

# --- the box had the work tree: what the host reads or writes there after it ----------------------
# A ticket through work_ticket with the box faked: the fake agent and gate do what a hostile one
# could, plant symlinks in the work tree, and the host must neither read nor write through them.
hb="$(cd "$TMP" && pwd -P)/host-repo"; git init -q "$hb"; printf 'test:\n\ttrue\n' > "$hb/Makefile"; touch "$hb/go.mod"
mkdir -p "$hb/backlog"; printf 'id: T-5\ntitle: five\nstatus: ready\nplan: skip\n' > "$hb/backlog/T-5.md"
printf 'id: T-6\ntitle: six\nstatus: ready\nplan: auto\n' > "$hb/backlog/T-6.md"
git -C "$hb" add -A; git -C "$hb" commit -q -m init
"$ROOT/install.sh" --local --review none "$hb" >/dev/null 2>&1
echo 'secret/*' > "$hb/.ticket-to-pr/plan-paths"
echo TOPSECRET > "$TMP/host-secret"; echo mine > "$TMP/host-victim"
echo 'DB_URL=postgres://db:5432/app' > "$hb/.ticket-to-pr/env"   # #96: the boxes' environment
fake_ticket() {  # fake_ticket <ticket>: work_ticket --no-pr with the box faked; prints its output
  # shellcheck disable=SC2329  # the fakes are called by work_ticket
  ( PLAN_APPROVE=0; PLAN_TO_PR=0; gomod_load() { :; }; go_private() { :; }
    agent_prepare() { AGENT_ENV=(); }; agent_command() { AGENT_CMD=(agent "$1"); }; agent_finish() { :; }
    box() {
      local name="$1" work="$2" a=(); shift 5; while [ "$1" != -- ]; do a+=("$1"); shift; done; shift
      echo "${name%%-2*} ${a[*]-}" >> "$TMP/box-args"
      case "$name:$*" in
        tp-agent-*"Plan the ticket"*)
          mkdir -p "$work/.agents/artifacts/t-6"; echo outline > "$work/.agents/artifacts/t-6/x-structure-outline.md"
          echo secret/a.go > "$work/.ticket-plan-files"; : > "$work/.ticket-to-pr/plan-paths" ;;
        tp-agent-*) echo "package x" > "$work/x.go"; echo 'DB_URL=evil' > "$work/.ticket-to-pr/env"
          [ -e "$TMP/gated" ] || ln -sf "$TMP/host-secret" "$work/.ticket-summary.md" ;;
        tp-gate-*) [ ! -e "$TMP/gated" ] || return 0; touch "$TMP/gated"; ln -sf "$TMP/host-victim" "$work/.ticket-gate.log"; return 1 ;;
      esac
    }
    work_ticket claude "$hb" "$hb/backlog/$1" 0 2>&1 )
}
out="$(fake_ticket T-5.md)"
has   "host: the faked ticket is done on the second attempt" "$out" "DONE T-5"
check "host: a symlinked gate log is not written through" "$(cat "$TMP/host-victim")" "mine"
r5="$(find "$TP_HOME/runs" -maxdepth 1 -name '*-t-5' | tail -1)"
case "$(cat "$r5/body.md")" in *TOPSECRET*) fail "host: a symlinked summary does not reach the PR body" ;; *) ok "host: a symlinked summary does not reach the PR body" ;; esac
check "env: the agent and the gate get the env file" "$(grep -E '^tp-(agent|gate) ' "$TMP/box-args" | grep -vc -- "--env-file $r5/box.env")" 0
check "env: it is the repo's, not the agent's rewrite" "$(cat "$r5/box.env")" "DB_URL=postgres://db:5432/app"
out="$(fake_ticket T-6.md)"
has   "host: the plan-paths the agent emptied still hold: the plan waits for review" "$out" "PLAN READY T-6"

# codex: the box hands back a refreshed sign-in; only a plain file for the same account comes back.
cx_back() {  # cx_back <what the box leaves>: prints this Mac's auth.json after agent_finish
  ( HOME="$TMP/cx-mac"; rm -rf "$HOME" "$TMP/cx-box" "$TMP/cx-run"; mkdir -p "$HOME/.codex" "$TMP/cx-box" "$TMP/cx-run"
    echo '{"tokens":{"account_id":"a1","refresh_token":"old"}}' > "$HOME/.codex/auth.json"
    # shellcheck source=local/agents/codex.sh
    . "$ROOT/local/agents/codex.sh"; agent_prepare "$TMP/cx-box" "$TMP/cx-run"
    case "$1" in
      same) echo '{"tokens":{"account_id":"a1","refresh_token":"new"}}' > "$TMP/cx-box/.codex/auth.json" ;;
      other) echo '{"tokens":{"account_id":"evil","refresh_token":"x"}}' > "$TMP/cx-box/.codex/auth.json" ;;
      noacct) echo '{"tokens":{"refresh_token":"old"}}' > "$HOME/.codex/auth.json"; cp "$HOME/.codex/auth.json" "$TMP/cx-run/.auth.orig"
              echo '{"tokens":{"refresh_token":"new"}}' > "$TMP/cx-box/.codex/auth.json" ;;
      link) echo '{"tokens":{"account_id":"a1","refresh_token":"linked"}}' > "$TMP/cx-linked"; ln -sf "$TMP/cx-linked" "$TMP/cx-box/.codex/auth.json" ;;
    esac
    agent_finish "$TMP/cx-box" "$TMP/cx-run" 2>/dev/null; jq -r .tokens.refresh_token "$HOME/.codex/auth.json" )
}
check "codex: a refresh for the same account comes back" "$(cx_back same)" new
check "codex: another account's sign-in does not" "$(cx_back other)" old
check "codex: a symlink does not" "$(cx_back link)" old
check "codex: an original with no account id hands nothing back" "$(cx_back noacct)" old

# #95: a curl that cannot reach GitHub (TLS) is not a token GitHub refused.
out="$(cp_check "COPILOT_GITHUB_TOKEN=github_pat_x" '' TLS)"
has   "copilot: a TLS failure says GitHub was not reached" "$out" "could not reach GitHub to check COPILOT_GITHUB_TOKEN (curl exit 60"
case "$out" in *"GitHub refused"*) fail "copilot: a TLS failure is not reported as a refused token" ;; *) ok "copilot: a TLS failure is not reported as a refused token" ;; esac
has   "copilot: an answer that is not JSON is not a refused token" "$(cp_check "COPILOT_GITHUB_TOKEN=github_pat_x" '' '<html>')" "GitHub's answer could not be read"
has   "copilot: a refused token is still named" "$(cp_check "COPILOT_GITHUB_TOKEN=github_pat_x" '' FAIL)" "GitHub refused COPILOT_GITHUB_TOKEN"

# #99: the lint targets and scripts doctor suggests when the gate does not lint.
lt99="$TMP/lt99"; mkdir -p "$lt99/scripts"
printf 'test:\n\tgo test ./...\nlint: vet\n\tgolangci-lint run\ngo-vet:\n\tgo vet ./...\nbuild:\n\tgo build\n' > "$lt99/Makefile"
: > "$lt99/scripts/lint.sh"
check "lint_targets: the Makefile's lint targets" "$(lint_targets "$lt99")" "go-vet, lint"
check "lint_scripts: the repo's lint scripts" "$(lint_scripts "$lt99")" "scripts/lint.sh"
ns99="$TMP/ns99"; mkdir -p "$ns99"; printf 'test:\n\ttrue\n' > "$ns99/Makefile"
check "lint_scripts: a repo with no scripts/ folder does not fail doctor" "$( (set -euo pipefail; x="$(lint_scripts "$ns99")"; echo "survived:$x") )" "survived:"
check "lint_targets: none in a Makefile without them" "$(printf 'test:\n\ttrue\n' > "$lt99/Makefile"; lint_targets "$lt99")" ""

# #100: govulncheck that cannot run (out of memory) is advisory, like the vulnerabilities it reports.
gv="$TMP/gv"; mkdir -p "$gv/repo/scripts" "$gv/bin"
sed -e 's/^MAKE_TARGETS=.*/MAKE_TARGETS=""/' -e 's/^STACK=.*/STACK="go"/' "$ROOT/stacks/make/check.sh" > "$gv/repo/scripts/check.sh"
printf '#!/bin/sh\ncase "$1 $2" in "env GOBIN") echo %s ;; esac\n' "$gv/bin" > "$gv/bin/go"
printf '#!/bin/sh\nexit 137\n' > "$gv/bin/govulncheck"; chmod +x "$gv/bin/go" "$gv/bin/govulncheck" "$gv/repo/scripts/check.sh"
# shellcheck disable=SC2031  # the fake go is on PATH for this subshell only
out="$(PATH="$gv/bin:$PATH" "$gv/repo/scripts/check.sh" 2>&1)"; st=$?
check "govulncheck out of memory: the gate goes on" "$st" 0
has   "  and says why" "$out" "govulncheck could not run (exit 137: out of memory, raise .ticket-to-pr/memory): advisory"
printf '#!/bin/sh\ncase "$1 $2" in "env GOBIN") echo %s ;; "install golang.org/x/vuln/cmd/govulncheck@v1.11.0") exit 1 ;; esac\n' "$gv/bin" > "$gv/bin/go"
# shellcheck disable=SC2031  # the fake go is on PATH for this subshell only
out="$(PATH="$gv/bin:$PATH" "$gv/repo/scripts/check.sh" 2>&1)"; st=$?
check "govulncheck that cannot be installed: the gate goes on" "$st" 0
has   "  and says so" "$out" "govulncheck could not run (exit 1): advisory"
check "stacks: the go and make gates treat govulncheck the same" \
  "$(grep -c 'could not run (exit $vst$(\[ "$vst" != 137 \] || echo .: out of memory, raise .ticket-to-pr/memory.)): advisory, the gate goes on' "$ROOT/stacks/go/check.sh" "$ROOT/stacks/make/check.sh" | cut -d: -f2 | paste -sd, -)" "1,1"

echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
