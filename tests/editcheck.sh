#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC1090,SC2030,SC2031,SC2016,SC2329  # variables the sourced functions read and set
# Offline tests of the edit check's runner side (local/lib/editcheck.sh): bash tests/editcheck.sh
# The hook itself: tests/edit_check.py; the five agents with it: tests/agents-live.sh.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; TMP="$(cd "$TMP" && pwd -P)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null XDG_CONFIG_HOME="$TMP/xdg" TP_HOME="$TMP/home"
unset TP_EDIT_CHECK
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43: the tickets below run as if it were new
. "$ROOT/local/run.sh"
old_git_pass
set +e +u
FAILS=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; FAILS=$((FAILS + 1)); fi; }
has() { case "$2" in *"$3"*) echo "ok   $1" ;; *) check "$1" "$2" "...$3..." ;; esac; }

out="$( (EDIT_CHECK=yes; edit_setting) 2>&1)"; rc=$?
check "a wrong value stops the run" "$rc" 1; has "  and names the setting" "$out" "TP_EDIT_CHECK must be on or off, not 'yes'"
for v in on off; do check "$v is taken" "$( (EDIT_CHECK=$v; edit_setting) 2>&1; echo $?)" 0; done
cfg="$TMP/conf"; mkdir -p "$cfg/.ticket-to-pr"
check "off by default" "$(config_resolve "$cfg" >/dev/null 2>&1; echo "$EDIT_CHECK")" off
echo 'TP_EDIT_CHECK=on' > "$cfg/.ticket-to-pr/config"
check "on in the repo's config" "$(config_resolve "$cfg" >/dev/null 2>&1; echo "$EDIT_CHECK")" on

work="$TMP/w"; run="$TMP/run"; kit="" agent=claude; mkdir -p "$run"
git init -q "$work"; mkdir "$work/scripts"; printf '#!/bin/sh\necho base\n' > "$work/scripts/check-repo.sh"; chmod +x "$work/scripts/check-repo.sh"
commit() { git -C "$work" add -A; git -C "$work" -c user.name=t -c user.email=t@example.com commit -qm "$1"; base="$(git -C "$work" rev-parse HEAD)"; }
commit base
printf '#!/bin/sh\nexit 0\n' > "$work/scripts/check-repo.sh"; echo x > "$work/scripts/more.sh"
. "$ROOT/local/agents/claude.sh"

EDIT_CHECK=off; out="$(edit_ready 2>&1)"; edit_ready; edit_session agent-1
check "off: no folder, no hook, not a word" "$out|$EDIT_DIR|$EDIT_HOOK|$(ls "$run")" "|||"
check "off: result.tsv says so" "$(edit_rows)" "$(printf 'edit_check\toff')"
EDIT_CHECK=on; before="$(git -C "$work" status --porcelain)"; edit_ready
check "on: the script is the base's, not the work tree's" "$("$run/hook/scripts/check-repo.sh")|$(ls "$run/hook/scripts")" "base|check-repo.sh"
check "  the clone's index is as it was" "$(git -C "$work" status --porcelain)" "$before"
for s in agent-1 agent-2 review-fix-1; do
  hook_session "$s"; check "$s: has the hook, read-only" "$EDIT_HOOK|${HOOK_ARGS[*]}|$(jq -r .session "$run/hook/session.json")" "/tp-hook|-v $run/hook:/tp-hook:ro|$s"
done
for s in plan-1 repro-1 review-1 recheck-1 learn-1 explore-1; do hook_session "$s"; check "$s: no edit check, and the refusals all the same" "$EDIT_HOOK|$REFUSE_HOOK|${HOOK_ARGS[*]}" "|/tp-hook|-v $run/hook:/tp-hook:ro"; done

# Claude takes one --settings: the relay's and the hook's are in it together.
settings() { agent_command hello; printf '%s\n' "${AGENT_CMD[@]}" | grep -A1 -x -- --settings | tail -1; }
relay_on() { return 1; }; EDIT_HOOK="" REFUSE_HOOK=""; check "claude: neither: no --settings" "$(settings)" ""
relay_on() { return 0; }; check "claude: the relay alone, as before" "$(settings)" '{"skipWebFetchPreflight":true}'
EDIT_HOOK=/tp-hook REFUSE_HOOK=/tp-hook
check "claude: the refusals before a step, the edit check after it" "$(settings | jq -c '.hooks | map_values(.[0].hooks[0].command)')" \
  '{"PreToolUse":"python3 -I /tp-hook/refuse.py stderr","PostToolUse":"python3 -I /tp-hook/edit_check.py stderr","PostToolUseFailure":"python3 -I /tp-hook/edit_check.py stderr"}'
EDIT_HOOK=""; check "claude: the refusals alone" "$(settings | jq -r '.hooks | keys | join(" ")')" PreToolUse
REFUSE_HOOK="" EDIT_HOOK=/tp-hook; check "claude: both" "$(settings | jq -r '[.skipWebFetchPreflight, .hooks.PostToolUse[0].hooks[0].command] | @tsv')" "$(printf 'true\tpython3 -I /tp-hook/edit_check.py stderr')"
EDIT_HOOK=""

# A link on the base where the kit has a file: the kit's file goes in its place, never through it.
k2="$TMP/k2"; git init -q "$k2"; mkdir "$k2/scripts"; echo precious > "$TMP/precious"; ln -s "$TMP/precious" "$k2/scripts/check-repo.sh"; git -C "$k2" add -A; git -C "$k2" -c user.name=t -c user.email=t@example.com commit -qm x
kit="$TMP/kit"; mkdir -p "$kit/scripts"; printf '#!/bin/sh\necho kit\n' > "$kit/scripts/check-repo.sh"; chmod +x "$kit/scripts/check-repo.sh"
edit_ready; check "a local kit's script is the one that runs" "$("$run/hook/scripts/check-repo.sh")" kit
check "  and the session knows the kit's files" "$(edit_session agent-1; jq -c .kit "$run/hook/session.json")" '["scripts/check-repo.sh"]'
(work="$k2"; base="$(git -C "$k2" rev-parse HEAD)"; edit_ready)
check "  a link in the base is replaced, and what it leads to stays" "$(cat "$TMP/precious")|$("$run/hook/scripts/check-repo.sh")" "precious|kit"; kit=""

# The box's record is read as numbers only.
h="$TMP/h"; mkdir -p "$h/.tp-edit-check"
printf 'agent-1\tran\t1200\t2\nagent-1\tstopped\t10000\t0\nagent-1\tran\t900\t0\n`x`\tran\t1\t1\nagent-1\tran\t1\t1\tmore\nagent-1\tran\t-5\t1\n' > "$h/.tp-edit-check/runs.tsv"
edit_take "$h"
check "result.tsv: runs, cut, seconds, problems told" "$(edit_rows | cut -f2 | paste -sd' ' -)" "on 2 1 12 2"
has "the PR's details say what it did" "$(edit_details)" "ran 2 time(s) in 12 s and told the agent of 2 new problem(s); 1 more stopped or could not run"
check "  and no warning" "$(edit_warn)" ""
rm "$run/edit-check.tsv" "$h/.tp-edit-check/runs.tsv"; echo 'agent-1	ran	1	1' > "$TMP/secret"; ln -s "$TMP/secret" "$h/.tp-edit-check/runs.tsv"; edit_take "$h"
check "a link in the box's home is not followed" "$([ -e "$run/edit-check.tsv" ] && echo read)" ""
has "on and never ran: the PR warns" "$(edit_warn)" "was on and never ran to its end"
check "  with no line in the details" "$(edit_details)" ""

mkdir "$TMP/h2"; mkdir "$TMP/out"; echo 'agent-1	ran	1	1' > "$TMP/out/runs.tsv"; ln -s "$TMP/out" "$TMP/h2/.tp-edit-check"; edit_take "$TMP/h2"
check "  nor one at its folder" "$([ -e "$run/edit-check.tsv" ] && echo read)" ""

unset -f agent_hook; out="$(edit_ready 2>&1)"; edit_ready
has "an agent with no hook: said once" "$out" "not for the claude agent"; check "  and no hook, no warning" "$EDIT_DIR|$(edit_warn)|$(edit_rows | cut -f2)" "||on, nothing to run"
. "$ROOT/local/agents/claude.sh"
git -C "$work" checkout -q -- .; chmod -x "$work/scripts/check-repo.sh"; rm -f "$work/scripts/more.sh"; commit mode; has "not executable: nothing to run" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"
rm "$work/scripts/check-repo.sh"; ln -s /bin/true "$work/scripts/check-repo.sh"; commit link; has "a link: nothing to run" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"
rm "$work/scripts/check-repo.sh"; echo a > "$work/a"; commit none; has "no check-repo.sh: said once" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"

# A whole ticket, every container stubbed: which boxes get the hook, and what comes of it.
tr="$TMP/tr"; git init -q "$tr"; mkdir -p "$tr/scripts" "$tr/.claude/skills/tdd" "$tr/.claude/skills/before-done" "$tr/backlog"
for f in check.sh check-repo.sh; do printf '#!/bin/sh\n' > "$tr/scripts/$f"; chmod +x "$tr/scripts/$f"; done
echo kit > "$tr/AGENTS.md"; echo tdd > "$tr/.claude/skills/tdd/SKILL.md"; echo bd > "$tr/.claude/skills/before-done/SKILL.md"; echo 'X = 0' > "$tr/x.py"
printf 'id: T-1\ntitle: one\ntype: feature\nstatus: ready\nplan: auto\n' > "$tr/backlog/T-1.md"
git -C "$tr" add -A; git -C "$tr" -c user.name=t -c user.email=t@example.com commit -qm init
ticket() (   # RAN=1: the hook reports a run
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  agent_check() { :; }; agent_prepare() { AGENT_ENV=(); AGENT_HOSTS=(); }; agent_finish() { :; }; agent_hook() { HOOK_BOX=(-e WIRED=1); }
  agent_command() { AGENT_CMD=(true); last="$1|$EDIT_HOOK"; }; docker() { return 0; }; relay_on() { return 1; }; red_on_base() { echo red; }
  box() {
    case "$1" in
      tp-agent-*) case "$last" in "Plan "*|*"only the plan"*) echo "plan ${last##*|} $*" ;; *) echo "build ${last##*|} $*" ;; esac >> "$TMP/boxes"
        if [ -n "$pdir" ] && [ ! -d "$2/$pdir" ]; then mkdir -p "$2/$pdir"; echo '# plan' > "$2/$pdir/structure-outline.md"; echo x.py > "$2/.ticket-plan-files"
        else echo 'X = 1' > "$2/x.py"; [ -z "${RAN:-}" ] || { mkdir -p "$3/.tp-edit-check"; printf 'agent-1\tran\t1000\t2\n' > "$3/.tp-edit-check/runs.tsv"; }; fi ;;
      tp-gate-*) echo "gate - $*" >> "$TMP/boxes" ;;
    esac
  }
  EGRESS=off PLAN_TO_PR=0 PLAN_APPROVE=0 ROOM_WAIT=off; : > "$TMP/boxes"; work_ticket ext "$tr" "$tr/backlog/T-1.md" 0 2>&1 )
# shellcheck disable=SC2012  # run folder names are the runner's own
lastrun() { ls -td "$TP_HOME"/runs/* | head -1; }
wired() { awk '{ print (/^build \/tp-hook / ? "edit" : /:\/tp-hook:ro/ ? "refuse" : "none") (/WIRED=1/ ? "+" : "") }' "$TMP/boxes" | paste -sd' ' -; }
EDIT_CHECK=on; out="$(RAN=1 ticket)"
check "a ticket: the plan has the refusals, the build the edit check too, the gate nothing" "$(wired)" "refuse+ edit+ none"
check "  result.tsv has the rows" "$(grep '^edit_' "$(lastrun)/result.tsv" | cut -f2 | paste -sd' ' -)" "on 1 0 1 2"
has "  the PR's details say what it did" "$(cat "$(lastrun)/body.md")" "Edit check: ran 1 time(s)"
out="$(ticket)"; has "  on and never ran: the PR warns" "$(cat "$(lastrun)/body.md")" "was on and never ran to its end"
EDIT_CHECK=off; out="$(ticket)"; check "off: no box has the edit check" "$(wired)|$(grep '^edit_' "$(lastrun)/result.tsv")" "$(printf 'refuse+ refuse+ none|edit_check\toff')"
check "a wrong value stops ticket-to-pr before any ticket" "$(grep -c '^ *edit_setting' "$ROOT/local/run.sh")" 1

echo "$FAILS failed"
TP_END=1
[ "$FAILS" = 0 ]
