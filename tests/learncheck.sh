#!/usr/bin/env bash
# shellcheck disable=SC2012,SC2016,SC2034,SC2154,SC2317,SC2329  # scripts as text; the runner's own functions, stubbed
# Offline tests for --learn's check (local/lib/learncheck.sh, checks.py): no docker, no agent, no network.
#   bash tests/learncheck.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1"; printf '  want it without: %s\n  got: %s\n' "$3" "$2" ;; *) ok "$1" ;; esac; }

# A Mac has no timeout command; the box has one.
mkdir "$TMP/bin"
command -v timeout >/dev/null || { cat > "$TMP/bin/timeout" <<'PERL'
#!/usr/bin/env perl
shift @ARGV if $ARGV[0] =~ /^--kill-after/;
my $secs = shift @ARGV;
my $pid = fork; if (!$pid) { setpgrp; exec @ARGV; exit 127 }
$SIG{ALRM} = sub { kill 'KILL', -$pid; waitpid $pid, 0; exit 124 }; alarm $secs;
waitpid $pid, 0; exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
PERL
chmod +x "$TMP/bin/timeout"; }

# --- check-repo.sh, put together -----------------------------------------------------------------
# put <old check-repo.sh or nothing> <check>: the script in a repo of its own, run as the gate runs it.
put() {
  rm -rf "$TMP/put"; mkdir -p "$TMP/put/scripts"; echo x > "$TMP/put/a"
  python3 -IB -c 'import sys
sys.path.insert(0, sys.argv[1])
import checks
sys.stdout.write(checks.script("- No x (from PR 1)", sys.argv[3], sys.argv[2]))' "$ROOT/local/lib" "$1" "$2" > "$TMP/put/scripts/check-repo.sh"
  chmod +x "$TMP/put/scripts/check-repo.sh"
  put_run
}
put_run() { local st=0 out; out="$(cd "$TMP/put" && ./scripts/check-repo.sh 2>&1)" || st=$?; echo "$(printf '%s' "$out" | paste -sd'|' -) rc=$st"; }
new='echo "a:1: no x"; exit 1' fine='exit 0'
check "a new file: a violation" "$(put "" "$new")" "a:1: no x rc=1"
check "  and none" "$(put "" "$fine")" " rc=0"
for old in $'#!/usr/bin/env bash\necho "a:2: old"; exit 3' $'#!/bin/bash -e\necho "a:2: old"\nfalse\nexit 0' \
           $'#!/usr/bin/env bash\ntrap "exit 7" EXIT\necho "a:2: old"' $'#!/bin/bash\n! echo "a:2: old" | grep .'; do
  want="$(mkdir -p "$TMP/put/scripts"; printf '%s\n' "$old" > "$TMP/put/scripts/check-repo.sh"; chmod +x "$TMP/put/scripts/check-repo.sh"; put_run)"
  check "an old check that fails still does, with the same status: $(printf '%s' "$old" | tail -n 1)" "$(put "$old"$'\n' "$fine")" "$want"
  has "  beside a new violation" "$(put "$old"$'\n' "$new")" "a:2: old|a:1: no x rc=${want##*=}"
done
passes=$'#!/usr/bin/env bash\ntrap "exit 0" EXIT\nexit 0\n'
check "an old check that passes does not hide the new one" "$(put "$passes" "$new")" "a:1: no x rc=1"
check "no option of an old check reaches the new one" "$(put $'#!/bin/bash -euf\nset -o pipefail\nexit 0\n' 'for f in scripts/*; do false | true; echo "$f:1: $unset_name"; done; exit 1')" "scripts/check-repo.sh:1:  rc=1"
once="$(put "$passes" "$new" >/dev/null; cat "$TMP/put/scripts/check-repo.sh")"
check "a second check goes beside the first" "$(put "$once"$'\n' 'echo "a:3: no y"; exit 1')" "a:1: no x|a:3: no y rc=1"
check "  in one frame" "$(grep -c CHECK_REPO_REST=1 "$TMP/put/scripts/check-repo.sh")" 1
check "  in a file the kit made too" "$(f="$(put "" "$new" >/dev/null; cat "$TMP/put/scripts/check-repo.sh")"; put "$f"$'\n' 'echo "a:3: no y"; exit 1')" "a:1: no x|a:3: no y rc=1"
(cd "$TMP/put/scripts" && bash check-repo.sh) > "$TMP/out" 2>&1; check "  run from its own folder" "$(paste -sd'|' "$TMP/out")" "a:1: no x|a:3: no y"
problem() { python3 -IB -c 'import sys
sys.path.insert(0, sys.argv[1])
import checks
print(checks.code_problem(sys.argv[2]))' "$ROOT/local/lib" "$1"; }
check "a script bash can read" "$(problem 'grep -n x a && exit 1; exit 0')" None
for bad in '' ') ; exit 0; (' 'if true' $'cat <<X\nhi' $'echo \033' "$(printf '%04001d' 0)"; do
  hasnt "not taken: $(printf '%.20s' "$bad" | tr -d '\033' | paste -sd' ' -)" "$(problem "$bad")" None
done

# --- a run of --learn ----------------------------------------------------------------------------
# A repo whose store/ must not import api/. PR 1 brought the mistake and fixed it in a later commit of its own;
# PR 2 fixed one that was there; PR 3 is another matter. Each is squashed, as GitHub does it.
up="$TMP/up"; git init -q "$up"; mkdir -p "$up/store" "$up/api" "$up/scripts"
put_file() { mkdir -p "$(dirname "$up/$1")"; printf '%s\n' "$2" > "$up/$1"; }
commit() { git -C "$up" add -A; git -C "$up" commit -qm "$1"; git -C "$up" rev-parse HEAD; }
squash() { # squash <n>: the branch pr as PR <n>, merged
  git -C "$up" update-ref "refs/pull/$1/head" pr; git -C "$up" checkout -q main
  git -C "$up" merge -q --squash pr >/dev/null; git -C "$up" commit -qm "PR $1"; git -C "$up" branch -qD pr; git -C "$up" rev-parse HEAD
}
put_file api/view.py 'import json'; put_file store/cache.py 'from api import view'
printf 'repo_check() { :; }\nif true; then\n  repo_check || exit 1\nfi\n' > "$up/scripts/check.sh"; commit init >/dev/null
git -C "$up" checkout -qb pr; put_file store/db.py 'import api.view'; said="$(commit 'add db')"
put_file store/db.py 'import json'; commit 'review: no api in store' >/dev/null; m1="$(squash 1)"
git -C "$up" checkout -qb pr; put_file store/cache.py 'import json'; commit 'fix layering' >/dev/null; m2="$(squash 2)"
git -C "$up" checkout -qb pr; put_file README.md 'hello'; commit readme >/dev/null; m3="$(squash 3)"
put_file store/old.py 'import api'; put_file store/more.py 'import json'; commit 'today' >/dev/null
git clone -q --mirror "$up" "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/repo"
good='grep -rnE "^(from|import) api" store | sed -E "s/^([^:]*:[0-9]+):.*/\1: pass the value in, store does not import api/" | grep . && exit 1
exit 0'
q1="store must not import the api package" q2="Fixed: the store imported the api package"

# learn <mode> [--no-pr]: --learn with the sessions, GitHub and docker stood in for. MODE picks what the session
# writes; CODE is its check, VERDICT the second session's answer on it, OPEN an open PR's branch.
learn() (
  export TP_HOME="$TMP/home-$1" PATH="$TMP/bin:$PATH"
  # shellcheck source=local/run.sh
  . "$ROOT/local/run.sh"
  MODE="$1" open_pr=1; [ "${2:-}" != --no-pr ] || open_pr=0
  repo="$TMP/repo" gate=0 PLAN_APPROVE=0 PLAN_TO_PR=0 TP_AGENT=fake TP_MODEL=m REVIEW_AGENT="" EGRESS=on learn_full=0 ISSUE="" REVISE=0 BEST_OF=1 CHECK_SECS=2
  [ "$MODE" != slow ] || CHECK_SECS=1
  learn_ready() { :; }; learn_network() { :; }; ROOM_WAIT=off
  learn_github() {
    case "$*" in
      *"repo view"*) echo https://forge.example/demo/project ;;
      *"pr list"*) [ "$MODE" != lookup ] || ! grep -q list "$TP_HOME/asked" 2>/dev/null || { echo "HTTP 502" >&2; return 1; }
        echo list >> "$TP_HOME/asked"; jq -n --arg b "${OPEN:-}" --arg body "${OPEN_BODY:-}" 'if $b == "" then [] else
          [{headRefName:$b,isCrossRepository:false,url:"https://forge.example/pull/9",number:9,createdAt:"2026-01-05T00:00:00Z",body:$body}] end' ;;
      *"pr create"*) case "$MODE$*" in rules-fail*) return 1 ;; nodraft*--draft*) return 1 ;; esac; printf '%s\n' "$*" >> "$TP_HOME/created" ;;
      *) "$@" ;;
    esac
  }
  learn_collect() {
    jq -nc --arg m1 "$m1" --arg m2 "$m2" --arg m3 "$m3" --argjson past "${PAST:-[]}" '$past + [
      {number:1,merged_at:"2026-01-01T00:00:00Z",created_at:"2026-01-01T00:00:00Z",merge_commit_sha:$m1,candidate:null},
      {number:2,merged_at:"2026-01-02T00:00:00Z",created_at:"2026-01-02T00:00:00Z",merge_commit_sha:$m2,candidate:null},
      {number:3,merged_at:"2026-01-03T00:00:00Z",created_at:"2026-01-03T00:00:00Z",merge_commit_sha:$m3,candidate:null}]' > "$run/pages"
    echo bot > "$run/rules-writers"
    python3 -IB -c 'import sys
sys.path.insert(0, sys.argv[1])
import learn, pathlib
learn.select_history(pathlib.Path(sys.argv[2]), False)' "$HERE/lib" "$run" || return 1
    jq -n --arg q1 "$q1" --arg q2 "$q2" --arg said "${SAID-$said}" '[
      {pr:3,kind:"comment",text:"An unrelated remark on the readme",time:"3",new:true,commit:""},
      {pr:2,kind:"description",text:$q2,time:"2",new:true},
      {pr:1,kind:"comment",text:$q1,time:"1",new:true,commit:$said}]' > "$run/evidence.json"
  }
  learn_session() {
    learn_prompt "$4" "$7" "$learn_checks" > "$1/$4.prompt"; cp "$1/turned-down.json" "$1/$4.declined"
    if [ "$4" = propose ]; then
      jq -n --arg q1 "$q1" --arg q2 "$q2" --arg code "${CODE-$good}" --arg mode "$MODE" '
        {file:"rules.md", rule:"- The store package never imports api.",
         sources:[{pr:1,kind:"comment",quote:$q1},{pr:2,kind:"description",quote:$q2}], check:$code} as $r |
        ($r | .rule = "- Say hello in the readme." | del(.check) | .sources[1] = {pr:3,kind:"comment",quote:"An unrelated remark on the readme"}) as $other |
        {rules: (if $mode == "both" or $mode == "two" or $mode == "rules-fail" then [$r, $other] else [$r] end | if $mode == "two" then .[1].check = $code else . end)}' > "$1/propose.json"
    else
      jq --arg verdict "${VERDICT-keep}" '{decisions: [.rules[] | {id, decision:"keep", reason:"holds", file:"store/more.py", fix:"no import"} +
        (if $verdict == "" then {} else {check:$verdict} end)]}' "$1/input.json" > "$1/challenge.json"
    fi
  }
  # The box: its command, here. Its name and network are kept for the test.
  box() { local name="$1" work="$2" net="$4"; shift 5; while [ "$1" != -- ]; do shift; done; shift
    echo "$name $net" > "$TP_HOME/box"; (cd "$work" && "$@"); }
  main_learn 2>&1; echo "rc=$?"
)
run_of() { ls -d "$TMP/home-$1"/runs/*-learn | tail -1; }
branch() { git -C "$TMP/origin.git" for-each-ref --format='%(refname:short)' "refs/heads/ticket/learn-$1*"; }

out="$(learn good)"; r="$(run_of good)"
has "a good check: proven on both PRs" "$out" "it flags the mistake in PR 1 and PR 2, and nothing new in the fix"
check "  in a box with no network" "$(sed 's/.* //' "$TMP/home-good/box")" none
has "  ends well" "$out" "rc=0"
b="$(branch check-)"
check "  it is pushed, alone, as an executable file" "$(git -C "$TMP/origin.git" diff --raw main "$b" | awk '{ print $2, $NF }')" "100755 scripts/check-repo.sh"
has "  its PR is a draft" "$(cat "$TMP/home-good/created")" "--draft"
body="$(cat "$r/check.md")"
has "  which says that a model wrote the code" "$body" "This adds code that a model wrote"
has "  where it was flagged" "$body" "PR 1, $(printf '%.12s' "$said") is flagged"
has "  what breaks it today" "$body" "store/old.py:1: pass the value in, store does not import api"
has "  and how much" "$body" "In today's code: 1"
has "  and links the PRs" "$body" "https://forge.example/demo/project/pull/2"
check "  no rules PR: the check is in the rule's place" "$(ls "$r"/rules.patch 2>/dev/null)$(wc -l < "$TMP/home-good/created" | tr -d ' ')" 1
git clone -q -b "$b" "$TMP/origin.git" "$TMP/after"
check "  it works where it landed" "$(cd "$TMP/after" && ./scripts/check-repo.sh; echo "rc=$?")" "store/old.py:1: pass the value in, store does not import api
rc=1"
has "  the sessions are asked for one" "$(cat "$r/propose.prompt")" "At most one of your rules may also carry"
has "  and to try to break it" "$(cat "$r/challenge.prompt")" '"check":"keep" or "check":"drop"'
out="$(TP_PR_READY=1 learn ready)"
has "TP_PR_READY=1: still a draft" "$(cat "$TMP/home-ready/created")" "--draft"

git -C "$TMP/origin.git" for-each-ref --format='delete %(refname)' refs/heads/ticket | git -C "$TMP/origin.git" update-ref --stdin
out="$(learn both)"
check "a rule and a check: two PRs" "$(cut -d' ' -f4-7 "$TMP/home-both/created" | sort | sed 's/learn-\(check-\)*.*/learn-\1/')$(branch '' | wc -l | tr -d ' ')" \
  "--draft --base main --head
--draft --base main --head2"
hasnt "  the rules PR leaves scripts/ alone" "$(cat "$(run_of both)/rules.patch")" scripts/
hasnt "  and does not repeat the check's rule" "$(cat "$(run_of both)/rules.patch")" "never imports api"

# falls <name> <why> [VAR=value...]: the check is dropped with the reason, and its rule is suggested as a rule.
# The runs go four at a time; falls_end reads them.
falls() {
  local name="$1" why="$2"; shift 2
  printf '%s\t%s\n' "$name" "$why" >> "$TMP/falls"
  (eval "$*"; learn "$name" --no-pr > "$TMP/falls-$name" 2>&1) &
  [ $(($(wc -l < "$TMP/falls") % 4)) != 0 ] || wait
}
falls_end() {
  local name why; wait
  while IFS=$'\t' read -r name why; do
    has "$name: dropped, with the reason" "$(cat "$TMP/falls-$name")" "$why"
    has "  its rule stays" "$(cat "$(run_of "$name")/rules.patch" 2>&1)" "+- The store package never imports api. (from PR 2)"
    check "  no check is saved" "$(ls "$(run_of "$name")"/check.patch "$(run_of "$name")"/check.md 2>/dev/null)" ""
  done < "$TMP/falls"
}
falls misses "it misses the mistake in PR 2" 'CODE='"'"'grep -rnE "^import api" store | sed -E "s/^([^:]*:[0-9]+):.*/\1: no/" | grep . && exit 1; exit 0'"'"
falls flags-fix "it flags the code that fixed the mistake in PR 1" 'CODE='"'"'grep -rnE "^(from|import) " store | sed -E "s/^([^:]*:[0-9]+):.*/\1: no/" | grep . && exit 1; exit 0'"'"
falls elsewhere "it misses the mistake in PR 1" 'CODE='"'"'grep -q "^import api" store/db.py && echo "api/view.py:1: no" && exit 1; exit 0'"'"
falls writes "it changes files in the repo" 'CODE="echo x > store/new.py; exit 0"'
falls edits "it changes files in the repo" 'CODE="echo x >> store/more.py; echo x >> api/view.py; exit 0"'
falls slow "it ran past its time limit" 'CODE="sleep 30"'
falls silent "it fails and prints nothing" 'CODE="exit 1"'
falls broken "it could not run" 'CODE="nosuchcommand; exit \$?"'
falls noise "names no file" 'CODE="$good"; CODE="echo total: 3; ${CODE/exit 0/exit 1}"'
falls unreadable "bash cannot read it" 'CODE="if"'
falls gone "commits with the mistake and its fix were not found" 'm2=1111111111111111111111111111111111111111'
falls refused "the second session did not keep it" 'VERDICT=drop'
falls unanswered "the second session did not keep it" 'VERDICT='
falls self "it flags its own text in scripts/check-repo.sh" 'CODE="git grep -nE \"^(from|import) api|nosuchword\" -- store scripts | sed -E \"s/^([^:]*:[0-9]+):.*/\\1: no/\" | grep . && exit 1; exit 0"'
falls_end
# Several at a time: none pushes.
mkdir "$TMP/bg"
SAID="" learn no-commit --no-pr > "$TMP/bg/no-commit" &
SAID="$(git -C "$TMP/origin.git" rev-parse refs/pull/1/head)" learn said-late --no-pr > "$TMP/bg/said-late" &
learn lookup > "$TMP/bg/lookup" &
learn two --no-pr > "$TMP/bg/two" &
wait
out="$(cat "$TMP/bg/no-commit")"
has "a comment with no commit: the PR's own commits are tried" "$out" "it flags the mistake in PR 1 and PR 2"
out="$(cat "$TMP/bg/said-late")"
has "a comment made once it was fixed: the same" "$out" "it flags the mistake in PR 1 and PR 2"
# A PR that forked before main lost a mistake, and did something else: main's own fix is not its proof.
git -C "$up" checkout -qb pr "$m1"; put_file README.md 'other words'; commit 'words' >/dev/null
git -C "$up" checkout -q pr; git -C "$up" update-ref refs/pull/2/head pr; git -C "$up" checkout -q main
git -C "$up" merge -q --squash -X theirs pr >/dev/null 2>&1; git -C "$up" commit -qm 'PR 2, other'; other="$(git -C "$up" rev-parse HEAD)"; git -C "$up" branch -qD pr
git -C "$up" remote add mirror "$TMP/origin.git"; git -C "$up" push -qf mirror main refs/pull/2/head
out="$(m2="$other"; learn not-its --no-pr)"
has "what main fixed meanwhile is not the PR's mistake" "$out" "it misses the mistake in PR 2"
# A rebase merge: main before it is before all of its commits, so a violation it leaves is still new.
git -C "$up" checkout -qb pr; put_file store/left.py 'import api'; put_file store/right.py 'import api'; commit two >/dev/null
put_file store/right.py 'import json'; commit 'fix one' >/dev/null; git -C "$up" update-ref refs/pull/2/head pr
git -C "$up" checkout -q main; put_file api/more.py 'import json'; commit 'main moves' >/dev/null
git -C "$up" cherry-pick pr~1 pr >/dev/null; rebased="$(git -C "$up" rev-parse HEAD)"; git -C "$up" branch -qD pr
git -C "$up" push -qf mirror main refs/pull/2/head
out="$(m2="$rebased"; learn rebased --no-pr)"
has "a rebase merge that leaves one is not a fix" "$out" "it flags the code that fixed the mistake in PR 2: store/left.py:1"

out="$(cat "$TMP/bg/lookup")"
has "an open check PR that can't be looked up: the run stops" "$out" "could not check for an open check PR"
hasnt "  before any session" "$out" "looking for lessons"
out="$(learn rules-fail)"
has "a rules PR that fails" "$out" "PR creation failed"
check "  takes the check PR with it, so the next run starts from the same place" "$(ls "$TMP/home-rules-fail/created" 2>/dev/null)$(ls "$(run_of rules-fail)"/check.patch | wc -l | tr -d ' ')" 1
out="$(TP_PR_READY=1 learn nodraft)"
has "no draft PRs here: says how to open it" "$out" "open it yourself from that branch"
hasnt "  and not that TP_PR_READY helps" "$out" "TP_PR_READY"
out="$(cat "$TMP/bg/two")"
has "two checks: one a run" "$out" "one check a run"

# What a later run knows.
body="$(cat "$(run_of good)/check.md")"
past="$(jq -nc --arg body "$body" '[{number:9,merged_at:null,created_at:"2026-01-05T00:00:00Z",merge_commit_sha:null,candidate:"bot",body:$body}]')"
out="$(PAST="$past" learn closed --no-pr)"
has "a check PR that was closed: its evidence counts as read" "$out" "No PRs merged since rules PR 9"
has "  and its lesson as turned down" "$(cat "$(run_of closed)/turned-down.json")" "never imports api"
# An open check PR: rules go on, with what came after it.
newer="$(jq -nc --arg m "$m3" '[{number:4,merged_at:"2026-01-04T00:00:00Z",created_at:"2026-01-04T00:00:00Z",merge_commit_sha:$m,candidate:null}]')"
out="$(OPEN=ticket/learn-check-20260105-000000-1 OPEN_BODY="$body" PAST="$newer" learn open)"
has "an open check PR: rules only, with its link" "$out" "Suggesting rules only, no check: a check PR is already open: https://forge.example/pull/9"
hasnt "  the session is not asked for a check" "$(cat "$(run_of open)/propose.prompt")" "may also carry"
has "  and is told its lesson is taken" "$(cat "$(run_of open)/propose.declined")" "never imports api"
has "  so the rule is not suggested either" "$out" "duplicate rule"
out="$(OPEN=ticket/learn-20260105-000000-1 learn rules-open)"
check "an open rules PR stops the run, as before" "$(printf '%s\n' "$out" | tail -2 | paste -sd'|' -)" "https://forge.example/pull/9|rc=0"

# Repos that get rules only.
only() { # only <name> <why>: $up as it stands, as the default branch
  commit "$1" >/dev/null; git -C "$up" push -qf mirror main
  out="$(learn "$1" --no-pr)"; has "$1: rules only, and why" "$out" "Suggesting rules only, no check: $2"
  has "  the rule is suggested" "$(cat "$(run_of "$1")/rules.patch" 2>&1)" "never imports api"
}
printf '#!/usr/bin/env python3\n' > "$up/scripts/check-repo.sh"; only python-check "scripts/check-repo.sh is not a bash script"
rm "$up/scripts/check-repo.sh"; echo 'npm test' > "$up/scripts/check.sh"; only node "scripts/check.sh has no step for scripts/check-repo.sh"
rm "$up/scripts/check.sh"; only local-kit "the gate, scripts/check.sh, is not in git"
# The kit's own gates, as a repo has them.
for s in go python; do
  mkdir -p "$up/scripts"; cp "$ROOT/stacks/$s/check.sh" "$up/scripts/check.sh"
  printf '#!/usr/bin/env bash\necho "api/view.py:1: old one"; exit 4\n' > "$up/scripts/check-repo.sh"; chmod +x "$up/scripts/check-repo.sh"
  commit "$s" >/dev/null; git -C "$up" push -qf mirror main
  out="$(learn "gate-$s" --no-pr)"; r="$(run_of "gate-$s")"
  hasnt "the $s gate: takes a check" "$out" "rules only"
  rm -rf "$TMP/after"; git clone -q "$TMP/origin.git" "$TMP/after"; git -C "$TMP/after" apply "$r/check.patch"
  check "  the repo's own check still fails, beside it" "$(cd "$TMP/after" && ./scripts/check-repo.sh | LC_ALL=C sort | paste -sd'|' -; cd "$TMP/after" && ./scripts/check-repo.sh >/dev/null; echo "rc=$?")" \
    "api/view.py:1: old one|store/left.py:1: pass the value in, store does not import api|store/old.py:1: pass the value in, store does not import api
rc=4"
done
TP_END=1
echo
if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
