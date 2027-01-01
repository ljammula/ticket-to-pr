#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC1090,SC2030,SC2031,SC2016  # variables the sourced functions read and set
# Offline tests of the edit check's runner side (local/lib/editcheck.sh): bash tests/editcheck.sh
# The hook itself: tests/edit_check.py; the five agents with it: tests/agents-live.sh.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; TMP="$(cd "$TMP" && pwd -P)"; trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null XDG_CONFIG_HOME="$TMP/xdg" TP_HOME="$TMP/home"
unset TP_EDIT_CHECK
. "$ROOT/local/run.sh"
set +e +u; trap 'rm -rf "$TMP"' EXIT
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
check "off: no folder, no hook, not a word" "$out|$EDIT_DIR|$EDIT_HOOK|${#EDIT_BOX[@]}|$(ls "$run")" "|||0|"
check "off: result.tsv says so" "$(edit_rows)" "$(printf 'edit_check\toff')"
EDIT_CHECK=on; before="$(git -C "$work" status --porcelain)"; edit_ready
check "on: the script is the base's, not the work tree's" "$("$run/hook/scripts/check-repo.sh")|$(ls "$run/hook/scripts")" "base|check-repo.sh"
check "  the clone's index is as it was" "$(git -C "$work" status --porcelain)" "$before"
for s in agent-1 agent-2 review-fix-1; do
  edit_session "$s"; check "$s: has the hook, read-only" "$EDIT_HOOK|${EDIT_BOX[*]}|$(jq -r .session "$run/hook/session.json")" "/tp-hook|-v $run/hook:/tp-hook:ro|$s"
done
for s in plan-1 repro-1 review-1 recheck-1 learn-1 explore-1; do edit_session "$s"; check "$s: no hook" "$EDIT_HOOK|${#EDIT_BOX[@]}" "|0"; done

# Claude takes one --settings: the relay's and the hook's are in it together.
settings() { agent_command hello; printf '%s\n' "${AGENT_CMD[@]}" | grep -A1 -x -- --settings | tail -1; }
relay_on() { return 1; }; EDIT_HOOK=""; check "claude: neither: no --settings" "$(settings)" ""
relay_on() { return 0; }; check "claude: the relay alone, as before" "$(settings)" '{"skipWebFetchPreflight":true}'
EDIT_HOOK=/tp-hook; check "claude: both" "$(settings | jq -r '[.skipWebFetchPreflight, .hooks.PostToolUse[0].hooks[0].command] | @tsv')" "$(printf 'true\tpython3 /tp-hook/edit_check.py stderr')"
EDIT_HOOK=""

kit="$TMP/kit"; mkdir -p "$kit/scripts"; printf '#!/bin/sh\necho kit\n' > "$kit/scripts/check-repo.sh"; chmod +x "$kit/scripts/check-repo.sh"
edit_ready; check "a local kit's script is the one that runs" "$("$run/hook/scripts/check-repo.sh")" kit; kit=""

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

unset -f agent_hook; out="$(edit_ready 2>&1)"; edit_ready
has "an agent with no hook: said once" "$out" "not for the claude agent"; check "  and no hook, no warning" "$EDIT_DIR|$(edit_warn)|$(edit_rows | cut -f2)" "||on, nothing to run"
. "$ROOT/local/agents/claude.sh"
git -C "$work" checkout -q -- .; chmod -x "$work/scripts/check-repo.sh"; rm -f "$work/scripts/more.sh"; commit mode; has "not executable: nothing to run" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"
rm "$work/scripts/check-repo.sh"; ln -s /bin/true "$work/scripts/check-repo.sh"; commit link; has "a link: nothing to run" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"
rm "$work/scripts/check-repo.sh"; echo a > "$work/a"; commit none; has "no check-repo.sh: said once" "$(edit_ready 2>&1)" "no scripts/check-repo.sh to run"

echo; echo "$FAILS failed"; [ "$FAILS" = 0 ]
