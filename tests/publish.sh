#!/usr/bin/env bash
# shellcheck extended-analysis=false  # these tests source the whole runner; the full analysis needs over 3 GB
# A publication through the real main: a fake docker (an external agent writes a file), a fake gh, a bare origin.
# A run ends between the push and the PR; a retry must end with one PR and one branch. tests/local.sh runs this
# against the kit and, in mutants() below, against copies with one safeguard removed, each of which must fail.
#   bash tests/publish.sh [<kit root> [<case>...]]      (cases: see CASES)
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"; [ $# = 0 ] || shift
CASES=(normal-ready bestof-ready normal-other bestof-other normal-moved bestof-moved normal-edited bestof-edited normal-spelled normal-samename normal-unlink normal-plain normal-lockdir normal-nopy normal-held normal-branch normal-slot normal-unlock normal-two normal-cut normal-term normal-preflight bestof-spelled)
TMP="$(mktemp -d)"; trap 'set -- $?; rm -rf "$TMP"; [ -n "${TP_END:-}" ] || { echo "STOPPED EARLY: ${0##*/} did not reach its last line"; exit 1; }; exit "$1"' EXIT
export TP_HOME="$TMP/tp-home" GIT_CONFIG_GLOBAL="$TMP/gitconfig" XDG_CONFIG_HOME="$TMP/xdg"
git config --global user.name test; git config --global user.email test@example.com
git config --global init.defaultBranch main
# shellcheck source=local/run.sh
. "$ROOT/local/run.sh"
set +e
fails=0
# shellcheck source=tests/gitattr.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/gitattr.sh"   # from this file's folder: a copy of the kit has only local/
old_git_pass   # a git older than 2.43 stops the runner at its version check; the rest runs as if git were new
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }

# fresh <name>: $pt, a bare origin, a clone with the kit's files and one ready ticket, a fake docker and gh.
fresh() {
  pt="$TMP/$1"; ptrepo=""; mkdir -p "$pt/bin" "$pt/ca"
  git init -q --bare "$pt/origin.git"; git clone -q "$pt/origin.git" "$pt/repo" 2>/dev/null
  mkdir -p "$pt/repo/scripts" "$pt/repo/.claude/skills/tdd" "$pt/repo/.claude/skills/before-done" "$pt/repo/backlog"
  printf '#!/bin/sh\n' > "$pt/repo/scripts/check.sh"; chmod +x "$pt/repo/scripts/check.sh"
  echo kit > "$pt/repo/AGENTS.md"; echo tdd > "$pt/repo/.claude/skills/tdd/SKILL.md"; echo bd > "$pt/repo/.claude/skills/before-done/SKILL.md"
  echo app > "$pt/repo/README.md"
  printf 'id: T-2\ntitle: two\nstatus: ready\nplan: skip\nsize: easy\n' > "$pt/repo/backlog/T-2.md"
  git -C "$pt/repo" add -A && git -C "$pt/repo" commit -qm init && git -C "$pt/repo" push -q origin main
  cat > "$pt/bin/docker" <<'EOS'
#!/bin/sh
# The external agent's box: write the change where it is mounted, and say it is done. All else succeeds.
echo "$*" >> "$PT_DIR/calls"
case "$*" in "ps -a"*) [ ! -f "$PT_DIR/hup" ] || kill -HUP "$(cat "$PT_DIR/hup")" ;; esac   # a second HUP, in the cleanup
case "$*" in
  "info --format"*) echo 8589934592 ;;
  "ps -q"*) echo id ;;   # the box is listed at once: the box lock is let go (room.py)
  "image inspect -f {{.Id}}"*) echo sha256:one ;;
  "image inspect"*) echo none ;;
  *.ticket-done*) w=""; p=""
    for a in "$@"; do case "$p" in -v) case "$a" in *:/work) w="${a%:/work}" ;; esac ;; esac; p="$a"; done
    echo feature > "$w/feature.txt"; echo "did it" > "$w/.ticket-summary.md"; touch "$w/.ticket-done"
    [ ! -f "$TP_HOME/publishing/publish-t-2.lock" ] || held "$TP_HOME/publishing/publish-t-2.lock" > "$PT_DIR/t-2-lock"
    [ -z "${PT_OTHER:-}" ] || touch "$PT_DIR/other" ;;   # someone else opens a PR while the agent works
esac
exit 0
EOS
  cat > "$pt/bin/gh" <<'EOS'
#!/bin/sh
# No draft PRs here: a create with --draft is refused. A list of open PRs is empty until $PT_DIR/other exists.
case "$1 $2" in
  "pr list") case "$*" in
      *--jq*) [ ! -f "$PT_DIR/other" ] || printf '7\thttps://github.com/o/r/pull/7\tticket/t-2-claude-1\n'
        case "$*" in *"ticket/t-2-("*) k=t-2 ;; *"ticket/t-3-("*) k=t-3 ;; *) k=none ;; esac   # code_prs's ticket, by its branches
        [ ! -f "$PT_DIR/heads" ] || awk -v k="ticket/$k-" 'index($0, k) == 1 { print NR "\thttps://github.com/o/r/pull/" NR "\t" $0 }' "$PT_DIR/heads" ;;
      *) echo '[]' ;; esac ;;
  "pr create") case "$*" in
      *--draft*) echo "draft pull requests are not supported in this repository" >&2; exit 1 ;;
      *) case "$PT_SLOW" in
           wait) for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do   # until the other run stands at the lock
                   ! grep -qs "is publishing a ticket of this name; waiting" "$PT_DIR/out1" "$PT_DIR/out2" || break; sleep 1; done ;;
           ?*) sleep 2 ;; esac
         case "$*" in *"--title T-3:"*) held "$TP_HOME/publishing/publish-t-3.lock" > "$PT_DIR/t-3-lock" ;; esac
         echo "$*" >> "$PT_DIR/created"; echo "$*" | sed 's/.*--head \([^ ]*\).*/\1/' >> "$PT_DIR/heads"; echo "https://github.com/o/r/pull/$(wc -l < "$PT_DIR/created" | tr -d ' ')" ;; esac ;;
esac
exit 0
EOS
  cat > "$pt/bin/held" <<'EOS'
#!/bin/sh
# held <lock file>: whether some process holds it
exec python3 -c 'import fcntl, sys
try:
    fcntl.flock(open(sys.argv[1], "a"), fcntl.LOCK_EX | fcntl.LOCK_NB)
    print("free")
except BlockingIOError:
    print("held")' "$1"
EOS
  chmod +x "$pt/bin/docker" "$pt/bin/gh" "$pt/bin/held"
}
# pt_main [VAR=value]... : the real main on the ticket, the fake docker and gh first on PATH.
pt_main() {
  ( PATH="$pt/bin:$PATH"; export PT_DIR="$pt" TP_CA_DIR="$pt/ca" TP_EXTERNAL_WAIT=60 TP_EGRESS=off EGRESS=off
    local kv; for kv in "$@"; do declare -x "$kv"; done
    BEST_OF="${TP_BEST_OF:-1}"   # bestof.sh read it when it was sourced
    # Runs at once here are subshells with one $$, so RANDOM alone would tell their run folders apart, and it
    # can repeat. Real runs are processes of their own. PT_RUN numbers them.
    [ -z "${PT_RUN:-}" ] || { unset RANDOM; RANDOM="$PT_RUN"; }
    main --agent external --no-base-gate "${ptrepo:-$pt/repo}" backlog/T-2.md ${pt_more:+"$pt_more"} 2>&1 )
}
pt_branches() { git --git-dir="$pt/origin.git" for-each-ref --format='%(refname)' refs/heads/ticket | wc -l | tr -d ' '; }
pt_claim() { printf '%s/publishing/%s' "$TP_HOME" "$(publish_key "$pt/repo" "$pt/repo/backlog/T-2.md")"; }   # this case's claim file
pt_claims() { if [ -f "$(pt_claim)" ]; then echo 1; else echo 0; fi; }
pt_prs() { if [ -f "$pt/created" ]; then wc -l < "$pt/created" | tr -d ' '; else echo 0; fi; }
pt_claim_get() { record_get "$(pt_claim)" "$1"; }   # a field of the claim

# A run that ends after its push (no draft PRs here, TP_PR_READY unset), then a retry that may open it.
interrupted() {  # interrupted <label> <env for both runs>...
  local label="$1"; shift
  out="$(pt_main "$@")"
  has "$label: the first run ends with the refusal and the way out" "$out" "NOT DONE T-2: gh pr create failed"
  has "$label: it names TP_PR_READY=1" "$out" "TP_PR_READY=1"
  check "$label: the branch is pushed and the claim kept" "$(pt_branches),$(pt_claims),$(pt_prs)" "1,1,0"
}

case_ready() {
  fresh "$1"; interrupted "$1" "${@:2}"
  out="$(pt_main TP_PR_READY=1 "${@:2}")"
  has   "$1: the retry recovers it" "$out" "ALREADY BUILT recovered the previous publication at https://github.com/o/r/pull/1"
  check "$1: one PR, ready as TP_PR_READY says, one branch, no claim" "$(pt_prs),$(grep -c -- --draft "$pt/created"),$(pt_branches),$(pt_claims)" "1,0,1,0"
}
case_other() {
  fresh "$1"; out="$(pt_main PT_OTHER=1 "${@:2}")"
  has   "$1: a PR opened meanwhile stops the claim" "$out" "another PR is open"
  check "$1: nothing pushed, no claim" "$(pt_branches),$(pt_claims),$(pt_prs)" "0,0,0"
}
case_moved() {
  fresh "$1"; interrupted "$1" "${@:2}"
  git clone -q "$pt/origin.git" "$pt/mover" 2>/dev/null
  git -C "$pt/mover" checkout -q "$(git --git-dir="$pt/origin.git" for-each-ref --format='%(refname:short)' refs/heads/ticket)"
  echo other > "$pt/mover/other.txt"; git -C "$pt/mover" add -A; git -C "$pt/mover" commit -qm other; git -C "$pt/mover" push -q origin HEAD
  out="$(pt_main TP_PR_READY=1 "${@:2}")"
  has   "$1: a branch that moved is not published" "$out" "Publication paused at"
  check "$1: no PR, the claim kept" "$(pt_prs),$(pt_claims)" "0,1"
}
case_edited() {
  fresh "$1"; interrupted "$1" "${@:2}"
  echo "an edit" >> "$(pt_claim_get body)"
  out="$(pt_main TP_PR_READY=1 "${@:2}")"
  has   "$1: a body that changed is not published" "$out" "Publication paused at"
  check "$1: no PR, the claim kept" "$(pt_prs),$(pt_claims)" "0,1"
}

ended() { cat "$TP_HOME"/runs/*/status.tsv 2>/dev/null; }
# One remote written two ways (a path, file://), two clones built at the same time: their keys differ, the
# publishing lock does not. One PR; the second run, held at the lock, sees it and stops.
case_spelled() {
  fresh "$1"; git clone -q "$pt/origin.git" "$pt/repo2" 2>/dev/null; git -C "$pt/repo2" remote set-url origin "file://$pt/origin.git"
  cp -R "$pt/repo/backlog" "$pt/repo/scripts" "$pt/repo/.claude" "$pt/repo/AGENTS.md" "$pt/repo2/" 2>/dev/null
  pt_main TP_PR_READY=1 PT_SLOW=wait PT_RUN=1 "${@:2}" > "$pt/out1" & local p1=$!
  ptrepo="$pt/repo2"; pt_main TP_PR_READY=1 PT_SLOW=wait PT_RUN=2 "${@:2}" > "$pt/out2" & local p2=$!
  wait "$p1" "$p2"
  check "$1: one PR, one branch" "$(pt_prs),$(pt_branches)" "1,1"
  has   "$1: the other run ends because the first one's PR is open" "$(cat "$pt/out1" "$pt/out2")" "another PR is open"
  has   "$1: and says it waited" "$(cat "$pt/out1" "$pt/out2")" "another run is publishing a ticket of this name; waiting"
}
# The same ticket name in two repositories: each publishes its PR, one after the other.
case_samename() {
  fresh "$1-a"; local pa="$pt"; fresh "$1-b"; local pb="$pt"
  ( pt="$pa"; pt_main TP_PR_READY=1 PT_SLOW=1 PT_RUN=1 "${@:2}" > "$pa/out" ) & local p1=$!
  ( pt="$pb"; pt_main TP_PR_READY=1 PT_SLOW=1 PT_RUN=2 "${@:2}" > "$pb/out" ) & local p2=$!
  wait "$p1" "$p2"
  check "$1: both publish" "$(cat "$pa/created" "$pb/created" 2>/dev/null | wc -l | tr -d ' ')" 2
  has   "$1: each ends DONE" "$(cat "$pa/out" "$pb/out")" "DONE T-2"
}
# The claim of a push that never landed cannot be removed (a folder that cannot be written): the ticket ends with its reason.
case_unlink() {
  [ "$(id -u)" != 0 ] || { ok "$1: skipped (root can write anywhere)"; return; }
  fresh "$1"; interrupted "$1" "${@:2}"
  git --git-dir="$pt/origin.git" for-each-ref --format='%(refname)' refs/heads/ticket | xargs -n1 git --git-dir="$pt/origin.git" update-ref -d
  chmod a-w "$TP_HOME/publishing"; out="$(pt_main TP_PR_READY=1 "${@:2}")"; chmod u+w "$TP_HOME/publishing"
  has   "$1: the claim cannot be removed: the result says so" "$out" "NOT DONE cannot remove the claim"
  has   "$1: and the run's record has it" "$(ended)" "cannot remove the claim"
}
# A lock that cannot be set up ends the ticket with a state and a reason, in the run's record.
case_plain() {
  fresh "$1"; rm -rf "$TP_HOME/publishing"; : > "$TP_HOME/publishing"; out="$(pt_main "${@:2}")"; rm -f "$TP_HOME/publishing"
  has "$1: a plain file where the folder goes: the result says so" "$out" "NOT DONE T-2: cannot create $TP_HOME/publishing"
  has "$1: and the run's record has it" "$(ended)" "cannot create $TP_HOME/publishing"
  check "$1: nothing was built" "$(pt_branches)" 0
}
case_lockdir() {
  fresh "$1"; mkdir -p "$(pt_claim).lock"; out="$(pt_main "${@:2}")"; rm -rf "$(pt_claim).lock"
  has "$1: a lock file that cannot be opened: the result says so" "$out" "NOT DONE T-2: cannot open $(pt_claim).lock"
  has "$1: and the run's record has it" "$(ended)" "cannot open $(pt_claim).lock"
}
case_nopy() {
  fresh "$1"; mkdir "$pt/nopy"; local d f b
  # shellcheck disable=SC2231  # one entry of each folder on PATH
  for d in $(printf '%s' "$PATH" | tr : ' '); do for f in "$d"/*; do b="${f##*/}"; case "$b" in (python3*) ;; (*) ln -s "$f" "$pt/nopy/$b" 2>/dev/null ;; esac; done; done
  out="$(pt_main PATH="$pt/bin:$pt/nopy" "${@:2}")"
  has "$1: no python3: the result says so" "$out" "NOT DONE could not lock"
  has "$1: and the run's record has it" "$(ended)" "python3 is needed"
}
# The lock is held by a program of a run that ended: the shell that took it is gone, its child keeps it.
case_held() {
  fresh "$1"; mkdir -p "$TP_HOME/publishing"
  ( exec 8>>"$(pt_claim).lock"; python3 -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_EX)'; exec sleep 60 ) & holder=$!
  sleep 1; out="$(pt_main "${@:2}")"; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  has "$1: a held lock: the result says a program of an ended run can hold it" "$out" "NOT DONE could not lock"
  has "$1: it says how to look" "$out" "a program of a run that ended (kill -9) still holds it: lsof $(pt_claim).lock"
  has "$1: and the run's record has it" "$(ended)" "still holds it"
  check "$1: nothing was built" "$(pt_branches)" 0
}
# A claim whose branch is cut short is incomplete, not a push that never landed; a claim without a slug is
# complete (a name with no ASCII letter has none).
case_branch() {
  fresh "$1"; interrupted "$1" "${@:2}"
  printf 'branch\tticket/t-2-ext\n' >> "$(pt_claim)"
  out="$(pt_main TP_PR_READY=1 "${@:2}")"
  has   "$1: a cut-short branch is not recovered" "$out" "has a branch \"ticket/t-2-ext\""
  check "$1: no PR, the claim kept" "$(pt_prs),$(pt_claims)" "0,1"
  fresh "$1-b"; interrupted "$1-b" "${@:2}"
  printf 'slug\t\n' >> "$(pt_claim)"
  has   "$1: an empty slug does not make it incomplete" "$(pt_main TP_PR_READY=1 "${@:2}")" "recovered the previous publication"
}
# Recovery takes the short lock too, and the limit ends the ticket with a result and where to look.
case_slot() {
  fresh "$1"; interrupted "$1" "${@:2}"; mkdir -p "$TP_HOME/publishing"
  ( exec 7>>"$TP_HOME/publishing/publish-t-2.lock"; python3 -c 'import fcntl; fcntl.flock(7, fcntl.LOCK_EX)'; exec sleep 60 ) & holder=$!
  sleep 1; out="$(pt_main TP_PR_READY=1 PUBLISH_WAIT=1 "${@:2}")"; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  has   "$1: recovery waits for the short lock, then ends" "$out" "NOT DONE t-2: still waiting for another run's publication after 1 s"
  has   "$1: it names lsof and the built commit's folder" "$out" "lsof $TP_HOME/publishing/publish-t-2.lock"
  has   "$1: and the folder" "$out" "the built commit is in"
  check "$1: no PR, the claim kept" "$(pt_prs),$(pt_claims)" "0,1"
}
# A child that keeps descriptors 7 and 8 open does not keep the locks once publish_unlock ran.
case_unlock() {
  fresh "$1"; mkdir -p "$TP_HOME/publishing"; local f="$TP_HOME/publishing/x.lock" rc=0
  ( exec 7>>"$f" 8>>"$f.2"; python3 -c 'import fcntl; fcntl.flock(7, fcntl.LOCK_EX); fcntl.flock(8, fcntl.LOCK_EX)' 2>/dev/null
    sleep 30 & kid=$!; publish_unlock
    python3 -c 'import fcntl, sys
fd = open(sys.argv[1], "a")
fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)' "$f"; r=$?; kill "$kid"; exit "$r" ) || rc=$?
  check "$1: the lock is free while a child still holds the descriptor" "$rc" 0
}
# Two tickets in one run: run_one lets go of the first one's locks before the second is built, and the second
# publishes under the lock of its own name.
case_two() {
  fresh "$1"; sed 's/T-2/T-3/; s/two/three/' "$pt/repo/backlog/T-2.md" > "$pt/repo/backlog/T-3.md"
  git -C "$pt/repo" add -A && git -C "$pt/repo" commit -qm more && git -C "$pt/repo" push -q origin main
  pt_more=backlog/T-3.md; out="$(pt_main TP_PR_READY=1 "${@:2}")"; pt_more=""
  check "$1: each has its PR" "$(pt_prs),$(pt_branches)" "2,2"
  check "$1: the first ticket's publishing lock is free while the second is built" "$(cat "$pt/t-2-lock" 2>/dev/null)" free
  check "$1: the second publishes under its own" "$(cat "$pt/t-3-lock" 2>/dev/null)" held
}
# TERM during the preflight, whose output nobody reads: the record names the step.
case_preflight() {
  local run i reader st=0
  if [ "$OLD_GIT" = 1 ]; then skip_old "$1: the real run.sh stops on this git"; return; fi
  fresh "$1"; mkfifo "$pt/pipe"; rm -f "$TP_HOME"/runs/*/status.tsv
  cat > "$pt/bin/docker" <<'EOS'
#!/bin/sh
case "$*" in "info --format"*) touch "$PT_DIR/there"; exec sleep 2 ;; esac
EOS
  cat "$pt/pipe" > "$pt/out" & reader=$!
  ( export PATH="$pt/bin:$PATH" PT_DIR="$pt" TP_CA_DIR="$pt/ca" TP_EGRESS=off
    exec "$ROOT/local/run.sh" --agent external --no-base-gate "$pt/repo" backlog/T-2.md > "$pt/pipe" 2>&1 ) & run=$!
  for ((i = 0; i < 300; i++)); do [ ! -f "$pt/there" ] || break; sleep 0.1; done
  { kill "$reader"; wait "$reader"; kill -TERM "$run"; wait "$run" || st=$?; } 2>/dev/null   # bash 3.2 says "Terminated" for an ended job
  if [ "$st" != 0 ]; then ok "$1: the run fails"; else fail "$1: the run fails"; fi
  has "$1: the run's record has the step" "$(ended)" "message	preflight stopped at Docker and image setup"
}
# A claim whose branch lost digits of its last number is not a push that never landed: no second build.
case_cut() {
  local whole cut
  fresh "$1"; interrupted "$1" "${@:2}"; whole="$(pt_claim_get branch)"
  for cut in "${whole%?}" "${whole%-*}-$(printf '%s' "${whole##*-}" | cut -c1)"; do
    printf 'branch\t%s\n' "$cut" >> "$(pt_claim)"
    out="$(pt_main TP_PR_READY=1 "${@:2}")"
    has   "$1: cut to ${cut##*-} of ${whole##*-}: refused" "$out" "has a branch \"$cut\" that is not"
    check "$1: cut to ${cut##*-}: nothing more is pushed, the claim kept" "$(pt_branches),$(pt_prs),$(pt_claims)" "1,0,1"
  done
}
# TERM, and a closed terminal's two HUPs, while the real run.sh (set -e and all) waits for another one's publication: its record says so, its cleanup
# runs, and bash prints no "Terminated" line (bash 3.2 may); the same when nobody reads its output any more (a closed terminal, a gone tee).
case_term() {
  local holder run i st reader="" how
  if [ "$OLD_GIT" = 1 ]; then skip_old "$1: the real run.sh stops on this git"; return; fi
  fresh "$1"; mkdir -p "$TP_HOME/publishing"; mkfifo "$pt/pipe"
  ( exec 7>>"$TP_HOME/publishing/publish-t-2.lock"; python3 -c 'import fcntl; fcntl.flock(7, fcntl.LOCK_EX)'; exec sleep 60 ) & holder=$!
  sleep 1
  for how in read gone; do
    st=0; rm -f "$TP_HOME"/runs/*/status.tsv "$pt/calls"; : > "$pt/out"
    cat "$pt/pipe" > "$pt/out" & reader=$!
    ( export PATH="$pt/bin:$PATH" PT_DIR="$pt" TP_CA_DIR="$pt/ca" TP_EXTERNAL_WAIT=60 TP_EGRESS=off TP_PR_READY=1
      exec "$ROOT/local/run.sh" --agent external --no-base-gate "$pt/repo" backlog/T-2.md > "$pt/pipe" 2>&1 ) & run=$!
    for ((i = 0; i < 300; i++)); do ! grep -q 'waiting up to' "$pt/out" || break; sleep 0.1; done
    [ "$how" = read ] || { kill "$reader"; wait "$reader"; } 2>/dev/null
    : > "$pt/calls"
    if [ "$how" = read ]; then kill -TERM "$run"; else echo "$run" > "$pt/hup"; kill -HUP "$run"; fi
    wait "$run" || st=$?
    check "$1 (output $how): the run ends with 130" "$st" 130
    has   "$1 (output $how): the run's record says it was interrupted" "$(ended)" "T-2: the run was interrupted (Ctrl-C, a closed terminal or kill). Its folder: $TP_HOME/runs/"
    check "$1 (output $how): with the state" "$(ended | grep -c "^state	interrupted$")" 1
    has   "$1 (output $how): the run's containers and volumes are looked for" "$(cat "$pt/calls")" "volume ls"
    [ "$how" = read ] || continue
    wait "$reader"; has "$1: the terminal has it too" "$(cat "$pt/out")" "INTERRUPTED T-2: the run was interrupted"
    check "$1: no line of bash's about the python3 that waited" "$(grep -c Terminated "$pt/out")" 0
  done
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
}

[ $# -gt 0 ] || set -- "${CASES[@]}"
for c in "$@"; do
  case "$c" in
    (bestof-*) if [ "$OLD_GIT" = 1 ]; then skip_old "$c: its attempts are runs of run.sh of their own"; else "case_${c#bestof-}" "$c" TP_BEST_OF=2; fi ;;
    (normal-*) "case_${c#normal-}" "$c" ;;
  esac
done
TP_END=1
tests_end
