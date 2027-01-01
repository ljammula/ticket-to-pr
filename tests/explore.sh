#!/usr/bin/env bash
# shellcheck extended-analysis=false  # these tests source the whole runner; the full analysis needs over 3 GB
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2317,SC2329  # literal backticks; settings and stubs for a subshell each
# Offline tests for the explorer (local/lib/explore.sh and explore.py, TP_EXPLORE): what is kept of its note,
# then whole tickets with every container stubbed. No docker, no agent. The five agents: tests/agents-live.sh.
#   bash tests/explore.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export TP_HOME="$TMP/tp-home" GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg" TP_EGRESS=off TP_RED_ON_BASE=off
unset TP_EXPLORE
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=tests/gitattr.sh
. "$ROOT/tests/gitattr.sh"   # a git older than 2.43: tests skipped by name and counted
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e   # run.sh sets -e; a test checks failures itself
old_git_pass

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# --- the setting ----------------------------------------------------------------------------------------
out="$( (EXPLORE=yes; explore_setting) 2>&1)"; check "a wrong value stops the run" "$?" 1
has "  and names the setting" "$out" "TP_EXPLORE must be on or off, not 'yes'"
for v in on off; do check "$v is taken" "$( (EXPLORE=$v; explore_setting) 2>&1; echo $?)" 0; done
cfg="$TMP/conf"; mkdir -p "$cfg/.ticket-to-pr"
check "off by default" "$(config_resolve "$cfg" >/dev/null 2>&1; echo "$EXPLORE")" off
echo 'TP_EXPLORE=on' > "$cfg/.ticket-to-pr/config"
check "on in the repo's config" "$(config_resolve "$cfg" >/dev/null 2>&1; echo "$EXPLORE")" on

# --- the note ------------------------------------------------------------------------------------------
n="$TMP/n"; git init -q "$n"; mkdir -p "$n/src"; echo x > "$n/src/a.py"; echo x > "$n/odd: name.py"; git -C "$n" add -A; git -C "$n" commit -qm base
keep() { printf '%b' "$1" | python3 "$HERE/lib/explore.py" "$n" HEAD; echo "rc=$?"; }
check "a path of the base, with its why" "$(keep 'src/a.py: holds parse()\n')" $'src/a.py: holds parse()\nrc=0'
check "a folder, a line number, a list mark, backticks, ./" "$(keep '- src/: new files go here\n* `src/a.py:12-20`: the loop\n./src/a.py: x\n')" \
  $'src/: new files go here\nsrc/a.py:12-20: the loop\n./src/a.py: x\nrc=0'
check "a path that holds a colon" "$(keep 'odd: name.py: odd\n')" $'odd: name.py: odd\nrc=0'
check "a search that led nowhere" "$(keep 'searched: a retry helper, none\n')" $'searched: a retry helper, none\nrc=0'
check "dropped: no such path, out of the repo, prose, a heading" "$(keep 'src/b.py: made up\n../x: up\n/etc/passwd: abs\nRun the tests first\n## Files\nsrc/a.py: kept\n')" $'src/a.py: kept\nrc=0'
check "the same line twice: once" "$(keep 'src/a.py: x\nsrc/a.py: x\n')" $'src/a.py: x\nrc=0'
check "control characters go" "$(keep 'src/a.py: a\033[2Jb\n')" $'src/a.py: a [2Jb\nrc=0'
check "nothing usable: exit 1" "$(keep 'no\n')" "rc=1"
check "at most 60 lines" "$(for i in $(seq 1 80); do echo "src/a.py: $i"; done | python3 "$HERE/lib/explore.py" "$n" HEAD | wc -l | tr -d ' ')" 60
check "at most 6,000 bytes, cut at a line" "$(for i in $(seq 1 50); do printf 'src/a.py: %0300d\n' "$i"; done | python3 "$HERE/lib/explore.py" "$n" HEAD | awk '{ b += length($0) + 1; if (length($0) != 310) odd = 1 } END { print (b <= 6000 && b > 5600), odd + 0 }')" "1 0"

# --- whole tickets ------------------------------------------------------------------------------------
xr="$TMP/xr"; git init -q "$xr"; mkdir -p "$xr/scripts" "$xr/.claude/skills/tdd" "$xr/.claude/skills/before-done" "$xr/backlog" "$xr/tests"
printf '#!/bin/sh\n' > "$xr/scripts/check.sh"; chmod +x "$xr/scripts/check.sh"
echo kit > "$xr/AGENTS.md"; echo tdd > "$xr/.claude/skills/tdd/SKILL.md"; echo bd > "$xr/.claude/skills/before-done/SKILL.md"; echo 'X = 0' > "$xr/x.py"
printf 'id: T-1\ntitle: one\ntype: feature\nstatus: ready\nplan: skip\n' > "$xr/backlog/T-1.md"
git -C "$xr" add -A; git -C "$xr" commit -qm init
# ticket: T-1 with TP_EXPLORE as EXPLORE has it. The explorer runs EXP_DO ($2: its checkout) and exits EXP_RC; the
# builder does BUILD_DO. What each saw is in $TMP/log: a line for each box, with its note, and the prompts.
ticket() {
  rm -rf "$TMP/log"; mkdir -p "$TMP/log"
  ( agent_check() { :; }; agent_prepare() { AGENT_ENV=(); AGENT_HOSTS=(); echo "$1" >> "$TMP/log/homes"; }; agent_finish() { :; }; review_agent_load() { :; }
    agent_secrets() { echo SECRETSECRETSECRET; }; agent_usage() { printf '10\t20\t0\t0\t0.5\n'; }
    agent_command() { AGENT_CMD=(true); printf '%s\n' "$1" >> "$TMP/log/prompts"; echo "${TP_MODEL:-}" >> "$TMP/log/models"; }
    docker() { return 0; }
    red_on_base() { echo red; }; test_cmd() { echo true; }
    box() {
      case "$1" in
        tp-review-*) echo "explore limit=$5 x=$(cat "$2/x.py")" >> "$TMP/log/boxes"; ls -A "$2" > "$TMP/log/explore-saw"; eval "${EXP_DO:-:}"; return "${EXP_RC:-0}" ;;
        tp-agent-*) if grep -q 'You write tests only' "$TMP/log/prompts" && [ ! -f "$TMP/log/wrote" ]; then
                      : > "$TMP/log/wrote"; echo "repro note=$(cat "$2/.ticket-explore.md" 2>/dev/null)" >> "$TMP/log/boxes"; mkdir -p "$2/tests"; echo 'def test_new(): assert 0' > "$2/tests/test_new.py"; return 0
                    fi
                    echo "build note=$(cat "$2/.ticket-explore.md" 2>/dev/null | paste -sd'|' -) x=$(cat "$2/x.py")" >> "$TMP/log/boxes"; echo 'X = 1' > "$2/x.py" ;;
        tp-gate-*) ls -A "$2" > "$TMP/log/gate-saw"; [ "${GATE_FAIL:-}" != 1 ] ;;
      esac
    }
    EGRESS=off PLAN_TO_PR=0 PLAN_APPROVE="${APPROVE:-0}"; export TP_GATE_RETRIES=1
    work_ticket ext "$xr" "${1:-$xr/backlog/T-1.md}" 0 2>&1 )
}
# shellcheck disable=SC2012  # run folder names are the runner's own
last() { ls -td "$TP_HOME"/runs/* | head -1; }
row() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$(last)/$2"; }
NOTE='printf "x.py: holds X\nnone.py: made up\n" > "$2/.ticket-explore.md"'

EXPLORE=off; out="$(EXP_DO="$NOTE" ticket)"
check "off: one session, the build, with the prompt as it was" "$(cat "$TMP/log/boxes")" "build note= x=X = 0"
check "  off in result.tsv, no session of its own in cost.tsv" "$(row explore result.tsv)|$(grep -c '^explore' "$(last)/cost.tsv")" "off|0"
plain="$(cat "$TMP/log/prompts")"

EXPLORE=on; out="$(EXP_DO="$NOTE; echo 'X = 9' > \"\$2/x.py\"; echo y > \"\$2/new.py\"" ticket)"
check "on: the explorer, then the build with what is kept of its note, and none of its other changes" "$(cat "$TMP/log/boxes")" $'explore limit=300 x=X = 0\nbuild note=x.py: holds X x=X = 0'
check "  the note and its files stay out of the change" "$(grep -c -e explore -e new.py "$TMP/log/gate-saw")" 0
check "  the ticket's own model" "$(TP_MODEL=some-model; EXP_DO="$NOTE" ticket >/dev/null; sort "$TMP/log/models" | uniq -c | tr -s ' ')" " 2 some-model"
has "  the build prompt calls it hints" "$(tail -1 "$TMP/log/prompts")" "They are hints, not part of the ticket"
check "  a home of its own" "$(sort -u "$TMP/log/homes" | wc -l | tr -d ' ')" 2
check "  result.tsv, and a session of its own in cost.tsv" "$(row explore result.tsv)|$(row explore cost.tsv)" "1 lines|10"
check "  its checkout is gone" "$(find "$(last)" -maxdepth 1 \( -name 'explore-tree*' -o -name review \) | wc -l | tr -d ' ')" 0
has "  the PR's details say so" "$(EXPLORE_STATE="1 lines"; explore_details)" "gave the builder a note of 1 lines"
out="$(GATE_FAIL=1 EXP_DO="$NOTE" ticket)"
check "a retry gets the same note; the explorer runs once" "$(sed 's/ x=.*//' "$TMP/log/boxes" | paste -sd, -)" "explore limit=300,build note=x.py: holds X,build note=x.py: holds X"

for c in "0|:|none: it wrote no note" "1|$NOTE|none: its session did not finish (exit 1; explore.log)" "124|$NOTE|none: stopped after 5 minutes" \
         "0|echo 'src/none.py: x' > \"\$2/.ticket-explore.md\"|none: no line of its note names a path in the repo" "0|ln -s /etc/passwd \"\$2/.ticket-explore.md\"|none: it wrote no note" \
         "0|echo 'x.py: SECRETSECRETSECRET' > \"\$2/.ticket-explore.md\"|none: its note held its own credential"; do
  out="$(EXP_RC="${c%%|*}" EXP_DO="$(d="${c#*|}"; echo "${d%|*}")" ticket)"
  check "${c##*|}: the build goes on without a note" "$(row explore result.tsv)|$(tail -1 "$TMP/log/boxes")|$(tail -1 "$TMP/log/prompts" | grep -c 'another session looked')|$(row result result.tsv)" "${c##*|}|build note= x=X = 0|0|pass"
done
out="$(EXP_RC=1 ticket)"; check "  and its prompt is the one without the explorer" "$(tail -1 "$TMP/log/prompts")" "$plain"

out="$(REPRO_ON=on; export TP_TESTS_FIRST=on; EXP_DO="$NOTE" ticket)"
check "with TP_TESTS_FIRST=on the test writer never sees the note, and its tests are kept" "$(sed 's/ x=.*//' "$TMP/log/boxes" | paste -sd, -)|$(row repro_files result.tsv)" \
  "repro note=,explore limit=300,build note=x.py: holds X|1"

cp "$xr/backlog/T-1.md" "$TMP/T-9.md"; sed -i.bak 's/T-1/T-9/' "$TMP/T-9.md"; out="$(EXP_DO="$NOTE" ticket "$TMP/T-9.md")"
check "a ticket that is not in the repo: the explorer gets it too" "$(grep -cx '.ticket.md' "$TMP/log/explore-saw")|$(row explore result.tsv)" "1|1 lines"

mkdir -p "$xr/.ticket-to-pr/plans/T-1"; echo '# plan' > "$xr/.ticket-to-pr/plans/T-1/plan.md"; echo x.py > "$xr/.ticket-to-pr/plans/T-1/plan-files"
out="$(APPROVE=1 EXP_DO="$NOTE" ticket)"
has "a saved plan, on a ticket that says plan: skip: said and skipped" "$out" "explore: skipped, the ticket has a plan"
check "  no session" "$(grep -c '^explore' "$TMP/log/boxes")|$(row explore result.tsv)" "0|skipped: the ticket has a plan"
rm -rf "$xr/.ticket-to-pr/plans"
skip() { ( REVISE=0 pdir="" AGENT_OUTSIDE=0 agent=ext EGRESS=on AGENT_RELAY=(a b c d); eval "$1"; explore_skip ); }
check "--revise: skipped" "$(run=x REVISE=1 pdir=""; ticket_explore 2>&1; echo "$EXPLORE_STATE")" $'explore: skipped, a revision\nskipped: a revision'
check "an agent outside the box: skipped" "$(skip AGENT_OUTSIDE=1)" "the agent works outside the box"
check "codex: only with the login relay" "$(skip agent=codex)|$(skip 'agent=codex TP_LOGIN_RELAY=off' | cut -c1-29)|$(skip 'agent=codex EGRESS=off' | cut -c1-29)|$(skip 'agent=claude EGRESS=off')" "|without the login relay codex|without the login relay codex|"

# --- what the explorer's box is given -----------------------------------------------------------------
# given <step>: review_session for that step, and what it asked for.
given() {
  ( run="$TMP/given" stamp=s net=n REVIEW_TIMEOUT=300 EGRESS=on COPILOT_FROM_APP=1; rm -rf "$run"; mkdir -p "$run/t"
    review_agent_load() { :; }; agent_check() { echo checked; }; agent_prepare() { AGENT_ENV=(); echo "from app: ${COPILOT_FROM_APP:-}"; }; agent_finish() { :; }; agent_secrets() { :; }; agent_usage() { :; }
    agent_command() { AGENT_CMD=(true); echo "model: $TP_MODEL"; }; egress_allow() { echo "hosts: $2"; }; relay_up() { :; }; relay_down() { :; }; box() { :; }
    review_session "$run" "$run/t" p ext some-model "$1" .note 2>&1 | paste -sd, - )
}
check "explorer: its model's API only, the ticket's model, no second look at the sign-in and no renewal" "$(given explore)" "from app: ,model: some-model,hosts: review"
check "  the cross-model review checks its own sign-in" "$(given review)" "checked,from app: 1,model: some-model,hosts: review"

# The repo's services are down while it looks: the builder's are fresh, and this box can't reach them.
out="$( (run="$TMP/given" work="$xr" base=HEAD kit="" rel=backlog/T-1.md pdir="" REVISE=0 AGENT_OUTSIDE=0 agent=ext; mkdir -p "$run"
  svc() { echo "svc $1"; }; review_session() { echo explorer; }; say() { :; }; ticket_explore) | paste -sd, -)"
check "the repo's services go down before the explorer starts" "$out" "svc down,explorer"
out="$( (run="$TMP/given" pdir="" REVISE=0 AGENT_OUTSIDE=0 agent=ext; svc() { return 1; }; git_stop() { echo stopped; }; review_session() { echo explorer; }; say() { :; }; ticket_explore; echo "rc=$?") | paste -sd, -)"
check "  and where the clone's git could not be masked after them, the ticket stops" "$out" "stopped,rc=1"

# --- a local kit, a note the base holds, a link in the note's place -------------------------------------
echo 'x.py: from the base' > "$xr/.ticket-explore.md"; git -C "$xr" add -f .ticket-explore.md; git -C "$xr" commit -qm note
out="$(ticket)"; check "a note the base holds is not taken for the explorer's" "$(row explore result.tsv)" "none: it wrote no note"
git -C "$xr" rm -q .ticket-explore.md; git -C "$xr" commit -qm "no note"
nl="$TMP/nl"; mkdir "$nl"; ln -s /etc/passwd "$nl/.ticket-explore.md"; notes_safe "$nl"; check "a link where the note goes is cleared after a box" "$([ -L "$nl/.ticket-explore.md" ] && echo there)" ""
lk="$xr/.ticket-to-pr/kit"; mkdir -p "$lk/scripts" "$lk/.agents/skills/tdd" "$lk/.agents/skills/before-done"; cp "$xr/scripts/check.sh" "$lk/scripts/"; echo "the kit's own text" > "$lk/AGENTS.md"
for s in tdd before-done; do echo "$s" > "$lk/.agents/skills/$s/SKILL.md"; done; echo /.ticket-to-pr/ >> "$xr/.git/info/exclude"
out="$(EXP_DO='cp "$2/AGENTS.md" "$TMP/log/agents"; '"$NOTE" ticket)"
check "a local kit: the explorer has it too" "$(grep -c "the kit's own text" "$TMP/log/agents" 2>/dev/null)|$(row explore result.tsv)" "1|1 lines"
check "the PR's details carry it" "$(grep -c 'gave the builder a note of 1 lines' "$(last)/body/verify" 2>/dev/null)" 1

# --- main checks the setting --------------------------------------------------------------------------
check "a wrong value stops ticket-to-pr before any box" "$( (cd "$xr" && agent_check() { :; }; need_tools() { :; }; load_agent() { :; }; need_docker() { echo docker; }; EXPLORE=maybe main --no-pr T-1) 2>&1 | grep -o -e "TP_EXPLORE must be on or off, not 'maybe'" -e '^docker')" "TP_EXPLORE must be on or off, not 'maybe'"

echo "$fails failed"
TP_END=1
[ "$fails" = 0 ]
