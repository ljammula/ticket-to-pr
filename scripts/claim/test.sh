#!/usr/bin/env bash
# Offline tests of claim.sh: a bare repository stands in for origin, and a fake gh (needs jq) for GitHub.
#   bash scripts/claim/test.sh
set -uo pipefail
command -v jq >/dev/null || { echo "scripts/claim/test.sh needs jq"; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; C="$HERE/claim.sh"
ALL="$(cd "$(mktemp -d)" && pwd -P)"
trap 'set -- $?; rm -rf "$ALL"; [ -n "${END:-}" ] || { echo "STOPPED EARLY: test.sh did not reach its last line"; exit 1; }; exit "$1"' EXIT
export GIT_CONFIG_GLOBAL="$ALL/gitconfig" GIT_CONFIG_NOSYSTEM=1 CLAIM_AS=cloud
unset TP_CHECK_QUIET TICKET_AUTHOR_CHECK   # set where the runner runs this very test
git config --global user.name tester; git config --global user.email tester@private.example
git config --global init.defaultBranch main; git config --global advice.detachedHead false
git config --global grep.patternType fixed; git config --global log.showSignature true   # a person's settings must not matter

ok()    { printf 'ok   %s\n' "$1"; }
fail()  { printf 'FAIL %s\n' "$1"; }
is()    { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1"; printf '  want: %s\n  got:  %s\n' "$3" "$2"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1"; printf '  want it to contain: %s\n  got: %s\n' "$3" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1"; printf '  want it without: %s\n  got: %s\n' "$3" "$2" ;; *) ok "$1" ;; esac; }

# --- a fake gh: GETs answer from files, POST and PATCH change them, every write goes to $FAKE/log ---------------
mkdir -p "$ALL/bin" "$ALL/nogh"
cat > "$ALL/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = api ] || exit 1; shift
[ ! -e "$FAKE/down" ] || { echo "gh: not signed in" >&2; exit 4; }
method=GET; jqf=.; path=""; fields='{}'
while [ $# -gt 0 ]; do case "$1" in
  -X) method="$2"; shift 2 ;; --jq) jqf="$2"; shift 2 ;;
  -f|-F) [ "$method" = PATCH ] || method=POST; fields="$(jq -c --arg k "${2%%=*}" --arg v "${2#*=}" '.[$k] = $v' <<< "$fields")"; shift 2 ;;
  *) path="$1"; shift ;; esac; done
out() { jq -r "$jqf"; }
lock() { until (set -C; : > "$FAKE/lock") 2>/dev/null; do sleep 0.05; done; }
p="${path%%\?*}"; q="${path#"$p"}"
case "$method $p" in
  "GET repos/o/r") echo '{"id":1}' | out ;;
  "GET repos/o/r/issues") [ ! -e "$FAKE/nolist" ] || exit 1; case "$q" in *page=[2-9]*) echo '[]' ;; *) if [ -e "$FAKE/lag" ] && [ "$(jq length "$FAKE/issues")" -gt 0 ]; then rm "$FAKE/lag"; exit 1; fi; cat "$FAKE/issues" ;; esac | jq '[.[] | select(.state == "open")]' | out ;;
  "GET repos/o/r/issues/"*) jq -e --argjson n "${p##*/}" '.[] | select(.number == $n)' "$FAKE/issues" > "$FAKE/one.$$" || { echo '{"message":"Not Found"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1; }; out < "$FAKE/one.$$" ;;
  "GET repos/o/r/pulls") h="${q#*head=o:}"; [ "$h" != "$q" ] || h=""; case "$q" in *state=all*) a=true ;; *) a=false ;; esac
    jq --arg h "$h" --argjson a "$a" '[.[] | select($a or .state == "open") | select($h == "" or .head.ref == $h)]' "$FAKE/pulls" | out ;;
  "GET repos/o/r/pulls/"*/files) echo '[{"filename":"a.go"},{"filename":"b.go"}]' | out ;;
  "POST repos/o/r/issues") [ ! -e "$FAKE/noissue" ] || exit 1; lock
    jq --argjson f "$fields" '. + [{number: (([.[].number] | max // 0) + 1), state: "open", title: $f.title}]' "$FAKE/issues" > "$FAKE/i2" && mv "$FAKE/i2" "$FAKE/issues"
    jq '.[-1]' "$FAKE/issues" > "$FAKE/one.$$"; rm -f "$FAKE/lock"; echo "issue $fields" >> "$FAKE/log"; sleep "${ISSUE_SLEEP:-0}"; out < "$FAKE/one.$$" ;;
  "POST repos/o/r/pulls") [ ! -e "$FAKE/nopr" ] || exit 1; echo "pr $fields" >> "$FAKE/log"
    jq --argjson f "$fields" '. + [{number: 900, state: "open", title: $f.title, body: $f.body, head: {ref: $f.head, repo: {full_name: "o/r"}}, base: {repo: {full_name: "o/r"}}}]' "$FAKE/pulls" > "$FAKE/p2" && mv "$FAKE/p2" "$FAKE/pulls"
    echo '{"html_url":"https://github.com/o/r/pull/900"}' | out ;;
  "PATCH "*) echo "patch $p $fields" >> "$FAKE/log" ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
GH
printf '#!/bin/sh\nexit 1\n' > "$ALL/nogh/gh"; chmod +x "$ALL/bin/gh" "$ALL/nogh/gh"
pull() { printf '{"number":%s,"state":"%s","merged_at":%s,"title":"%s","body":"%s","head":{"ref":"%s","repo":{"full_name":"%s"}},"base":{"repo":{"full_name":"o/r"}}}' "$1" "$2" "$([ "$2" = merged ] && echo '"2026-01-01"' || echo null)" "$3" "$4" "$5" "${6:-o/r}"; }
OLD_PATH="$PATH"
with_gh() { PATH="$ALL/bin:$OLD_PATH"; }
no_gh()   { PATH="$ALL/nogh:$OLD_PATH"; }

# fresh: a new origin and two clones of it, $TMP/a and $TMP/b
fresh() {
  rm -rf "$TMP/github" "$TMP/a" "$TMP/b" "$TMP/seed" "$FAKE"; mkdir -p "$FAKE"; echo '[]' > "$FAKE/issues"; echo '[]' > "$FAKE/pulls"; : > "$FAKE/log"
  git init -q --bare "$ORIGIN"; git init -q "$TMP/seed"
  (cd "$TMP/seed" && echo one > f && git add f && git commit -qm one && git push -q "$ORIGIN" main)
  git clone -q "$ORIGIN" "$TMP/a"; git clone -q "$ORIGIN" "$TMP/b"
}
# run <clone> <args>...: $out and $rc
run() { local d="$1"; shift; out="$(cd "$TMP/$d" && bash "$C" "$@" 2>&1)"; rc=$?; }
tip() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$1"; }
# race <n> <args>...: n clones claim at once; $won how many exited 0, $lost how many exited 3, or 4 (it saw the winner's issue
# in time), which $late counts
race() {
  local n="$1" i; shift; won=0; lost=0; late=0
  for i in $(seq "$n"); do [ -d "$TMP/r$i" ] || git clone -q "$ORIGIN" "$TMP/r$i"; done
  for i in $(seq "$n"); do (cd "$TMP/r$i" && bash "$C" "$@" > "$TMP/r$i.out" 2>&1; echo $? > "$TMP/r$i.rc") & done; wait
  for i in $(seq "$n"); do case "$(cat "$TMP/r$i.rc")" in 0) won=$((won + 1)) ;; 3) lost=$((lost + 1)) ;; 4) lost=$((lost + 1)); late=$((late + 1)) ;; *) cat "$TMP/r$i.out" ;; esac; done
  rm -rf "$TMP"/r[0-9] "$TMP"/r[0-9].rc
}


# --- the lock ---------------------------------------------------------------------------------------------------
t_lock() {
fresh
bad=0; for i in 1 2 3 4 5 6 7 8; do race 4 "$i"; [ "$won/$lost" = 1/3 ] || { bad=$((bad + 1)); echo "round $i: $won won, $lost lost"; }; done
is "race: of 4 clones at once, one wins, 8 times over" "$bad" 0
fresh; run a 218; is "claim: exit 0" "$rc" 0; has "claim: says so" "$out" "CLAIMED 218 as cloud (claim id "
id="$(printf '%s\n' "$out" | sed -nE 's/.*claim id ([0-9a-f]+)\).*/\1/p' | head -1)"
is "claim: the branch is checked out" "$(git -C "$TMP/a" symbolic-ref --short HEAD)" claim/218
is "claim: and pushes with a plain git push" "$(cd "$TMP/a" && echo x > x && git add x && git commit -qm work && git push -q 2>&1; echo $?)" 0
run b '#218'; is "taken: exit 3" "$rc" 3; has "taken: by whom, how alive" "$out" "TAKEN 218: held by cloud, claimed 0 min ago, last commit 0 min ago, 1 commits (claim id $id)"
is "taken: no branch made" "$(git -C "$TMP/b" branch --list 'claim/*')" ""
run a 218; is "taken: also for the clone that has it" "$rc" 3; has "taken: the id tells its holder" "$out" "$id"
hasnt "public: no address of the machine's git" "$(git -C "$ORIGIN" log --format=fuller claim/218~1 -1)" private.example
hasnt "public: no host name" "$(git -C "$ORIGIN" log --format=fuller claim/218~1 -1 | tr '[:upper:]' '[:lower:]')" "$(hostname | sed 's/\..*//' | tr '[:upper:]' '[:lower:]')"
run b --list; has "list: the claim" "$out" "claim/218: held by cloud"

printf '#!/bin/sh\nexit 1\n' > "$TMP/b/.git/hooks/pre-push"; chmod +x "$TMP/b/.git/hooks/pre-push"
echo two >> "$TMP/b/f"; run b 219; is "hook: a pre-push hook does not hold the claim up" "$rc" 0
is "dirty folder: left where it was" "$(git -C "$TMP/b" symbolic-ref --short HEAD)" main; has "dirty folder: a worktree is offered" "$out" "git worktree add $TMP/b-219 claim/219"
for i in 1 2 3 4 5; do git clone -q "$ORIGIN" "$TMP/one"; (cd "$TMP/one" && bash "$C" "4$i" > "$TMP/1" 2>&1) & (cd "$TMP/one" && bash "$C" "5$i" > "$TMP/2" 2>&1) & wait
  [ "$(cat "$TMP/1" "$TMP/2" | grep -c "checked out here")/$(cat "$TMP/1" "$TMP/2" | grep -c ^CLAIMED)" = 1/2 ] || { echo "folder shared in round $i"; cat "$TMP/1" "$TMP/2"; }; rm -rf "$TMP/one"; done > "$TMP/shared"
is "one folder, two sessions: one is checked out, 5 times over" "$(cat "$TMP/shared")" ""
git clone -q --depth 1 "file://$ORIGIN" "$TMP/s"; run s 220; is "shallow clone: claims" "$rc" 0
run s 218; has "shallow clone: names the holder of another" "$out" "$id"; rm -rf "$TMP/s"

}

# --- tickets ----------------------------------------------------------------------------------------------------
t_tickets() {
fresh; run a T-7; is "ticket: exit 0" "$rc" 0; has "ticket: the lock only" "$out" "The lock only"; is "ticket: no branch here" "$(git -C "$TMP/a" branch --list 'claim/*')" ""
run b t-007; is "ticket: T-7 and t-007 are one" "$rc" 3
mkdir "$TMP/a/backlog"; printf -- '---\nid: T-139\ntitle: Read attributes\n---\nCloses #222\n' > "$TMP/a/backlog/T-139-attr.md"
run a T-139; has "ticket: claimed with the issue it closes" "$out" "CLAIMED t-139 222"; run b 222; is "ticket: so the issue is taken" "$rc" 3; has "ticket: by the ticket's claim" "$out" "TAKEN 222 (as claim/t-139)"
run b T-139; is "ticket: and the ticket, where its file is not" "$rc" 3
run b --list; has "ticket: listed as one" "$out" "claim/222: with claim/t-139"
run b --release 222 ; t="$(tip claim/t-139)"; has "ticket: the issue's release is the ticket's" "$out" "--release claim/t-139 $t"; run b --release claim/t-139 "$t"; is "ticket: released" "$rc" 0
run b 222; is "ticket: then the issue is free" "$rc" 0; run a T-139; is "ticket: and holds the ticket" "$rc" 3; is "ticket: which was not locked by half" "$(git -C "$ORIGIN" log -1 --format=%s claim/t-139)" "release t-139"
git -C "$TMP/a" worktree add -q "$TMP/w"; cp "$TMP/a/backlog/T-139-attr.md" "$TMP/a/backlog/T-150-x.md"; run w T-150; is "ticket: a worktree reads the main folder's file" "$rc" 3
printf 'Closes #301\nFixes #302\n' > "$TMP/a/backlog/T-151-x.md"; run a T-151; run b 302; is "ticket: each issue it closes is taken" "$rc" 3
printf 'Closes #300\n' > "$TMP/a/backlog/T-152-x.md"; (cd "$TMP/a" && bash "$C" T-152 > "$TMP/1" 2>&1; echo $? > "$TMP/1.rc") & (cd "$TMP/b" && bash "$C" 300 > "$TMP/2" 2>&1; echo $? > "$TMP/2.rc") & wait
is "ticket and issue at once: one wins" "$(sort "$TMP/1.rc" "$TMP/2.rc" | paste -sd/ -)" 0/3
(cd "$TMP/seed" && mkdir -p backlog && printf 'Closes #305\n' > backlog/T-155-x.md && git add backlog && git commit -qm ticket && git push -q "$ORIGIN" main); run a 305; mkdir -p "$TMP/b/sub"; run b/sub T-155
is "ticket: its file is read from origin, not from an old clone" "$rc" 3
(cd "$TMP/seed" && git commit -q --allow-empty -m "T-160: done" && git push -q "$ORIGIN" main); run b T-160; has "ticket: a commit that did it is named" "$out" "main already has a commit for t-160"
run b T-GH222; is "ticket: and the runner's name for it" "$rc" 3
git -C "$TMP/b" switch -q main; run b T-140 --pr; is "ticket --pr: works on the branch" "$(git -C "$TMP/b" symbolic-ref --short HEAD)" claim/t-140

out="$(cd "$TMP/b" && TP_CHECK_QUIET=1 bash "$C" T-141 2>&1)"; is "in the runner's box: goes on" "$?" 0; touch "$TMP/b/.ticket.md"; run b T-141; is "in the runner's box: also by its ticket file" "$rc" 0; run b --list; has "in the runner's box: --list still lists" "$out" "claim/t-140"; is "in the runner's box: claims nothing" "$(tip claim/t-141)" ""

}

# --- release ----------------------------------------------------------------------------------------------------
t_release() {
fresh; run a 218; (cd "$TMP/a" && echo x > x && git add x && git commit -qm work && git push -q); t="$(tip claim/218)"
run b --release 218; is "release: looks first" "$rc" 3; has "release: gives the command" "$out" "--release claim/218 $t"; is "release: nothing moved" "$(tip claim/218)" "$t"
(cd "$TMP/a" && git commit -q --allow-empty -m more && git push -q)
run b --release claim/218 "$t"; is "release: refused once the holder pushed" "$rc" 3; has "release: says why" "$out" "moved since you looked"
t="$(tip claim/218)"; run b --release claim/218 "$t"; is "release: with the right commit" "$rc" 0
is "release: the work is still on the branch" "$(git -C "$ORIGIN" merge-base --is-ancestor "$t" claim/218; echo $?)" 0
run b --list; has "list: not a released one" "$out" "no claims"
is "release: the old holder's next push fails" "$(cd "$TMP/a" && git commit -q --allow-empty -m late && git push -q >/dev/null 2>&1; echo $?)" 1
run a 218; is "claim again: not over unpushed commits of this clone" "$rc" 1; has "claim again: says how to keep them" "$out" "git branch -m claim/218 old/218"
race 4 218; is "claim again: one of 4 wins" "$won/$lost" 1/3
is "claim again: starts from main's files" "$(git -C "$ORIGIN" diff --stat main claim/218)" ""
is "claim again: the old work is in its history" "$(git -C "$ORIGIN" merge-base --is-ancestor "$t" claim/218; echo $?)" 0
}

# --- after a merge, after a rebase ----------------------------------------------------------------------------------
t_merge() {
# after a squash merge, main carries the claim's own message; the holder merges main and goes on
fresh; mkdir "$TMP/a/backlog"; printf 'Closes #222\n' > "$TMP/a/backlog/T-139-a.md"; run a T-139 --pr
(cd "$TMP/a" && echo p > p && git add p && git commit -qm part && git push -q
 m="$(git log --format=%B main..HEAD)"; cd "$TMP/seed" && echo p > p && git add p && git commit -qm "T-139: part 1

$m" && git push -q "$ORIGIN" main; cd "$TMP/a" && git pull -q --no-rebase --no-edit origin main && git push -q) >/dev/null 2>&1
run b 222; is "squash merged in part: the issue is still held" "$rc" 3; has "squash merged in part: by the same claim" "$out" "as claim/t-139"
(cd "$TMP/seed" && git pull -q --no-rebase --no-edit "$ORIGIN" claim/t-139 && git push -q "$ORIGIN" main) >/dev/null 2>&1; run b 222; is "then merged by a merge commit: still held" "$rc" 3
# a lock the runner's merged PR leaves behind says so
fresh; run a T-132; (cd "$TMP/seed" && git commit -q --allow-empty -m "Other work" -m "T-132: ticket written" && git commit -q --allow-empty -m "T-132 ticket: its limits" && git push -q "$ORIGIN" main); run b T-132; hasnt "merged: not before" "$out" MERGED
(cd "$TMP/seed" && git commit -q --allow-empty -m "T-132: done" && git push -q "$ORIGIN" main); run b T-132; is "merged: still taken" "$rc" 3; has "merged: but says it can be released" "$out" "MERGED (main has "
run b --release T-132 "$(tip claim/t-132)"; run b T-132; is "merged: and claimed again" "$rc" 0
}

# --- after a rebase, or a look at the list ----------------------------------------------------------------------------
t_rebase() {
# a release that a rebase copied over newer work is no release
fresh; run a 218; run b --release claim/218 "$(tip claim/218)"; run b 218
(cd "$TMP/seed" && git commit -q --allow-empty -m two && git push -q "$ORIGIN" main); git clone -q "$ORIGIN" "$TMP/c"; (cd "$TMP/c" && git switch -q claim/218 && git rebase -q main && git push -q -f) >/dev/null 2>&1
is "rebased claim: the release is the last commit" "$(git -C "$ORIGIN" log -1 --format=%s claim/218)" "release 218"; run b 218; is "rebased claim: still taken" "$rc" 3
# a rebase or an amend, though forbidden, never makes a live claim look free: not one made over an old pointer...
for w in "" work; do
  fresh; mkdir "$TMP/a/backlog"; printf 'Closes #218\n' > "$TMP/a/backlog/T-132-x.md"; run a T-132; run b --release T-132 "$(tip claim/t-132)"; run b 218
  (cd "$TMP/seed" && git commit -q --allow-empty -m two && git push -q "$ORIGIN" main
   cd "$TMP/b" && { [ -z "$w" ] || { echo w > w; git add w; git commit -qm w; }; git fetch -q; git rebase -q origin/main; git push -q -f; }) >/dev/null 2>&1
  run a 218; is "rebased over an old pointer${w:+, with work}: still taken" "$rc" 3
  run a --release claim/218 "$(tip claim/218)"; run a 218 --lock; is "rebased over an old pointer${w:+, with work}: can be released" "$rc" 0
done
# ... nor the issue of a ticket's claim
fresh; mkdir "$TMP/a/backlog"; printf 'Closes #218\n' > "$TMP/a/backlog/T-132-x.md"; run a T-132 --pr
(cd "$TMP/seed" && git commit -q --allow-empty -m two && git push -q "$ORIGIN" main; cd "$TMP/a" && echo w > w && git add w && git commit -qm w && git fetch -q && git rebase -q origin/main && git push -q -f) >/dev/null 2>&1
run b 218; is "a rebased ticket: its issue is still taken" "$rc" 3
# an old holder that looked at the list has not "seen" the new holder's work
fresh; run a 5; run b --release claim/5 "$(tip claim/5)"; run b 5; (cd "$TMP/b" && git commit -q --allow-empty -m new && git push -q); run a --list
is "old holder: --force-with-lease fails after --list" "$(cd "$TMP/a" && git commit -q --amend --allow-empty -m mine && git push -q --force-with-lease >/dev/null 2>&1; echo $?)" 1
run a 5; has "claim again: counts only the new holder's commits" "$out" " 1 commits"

}

# --- no network, a lost answer, a refusal -------------------------------------------------------------------------
t_faults() {
fresh; mv "$ORIGIN" "$ORIGIN.off"; run a 218; is "no network: exit 1" "$rc" 1; has "no network: says nothing was claimed" "$out" "Nothing was claimed"
is "no network: no branch here" "$(git -C "$TMP/a" branch --list 'claim/*')" ""; mv "$ORIGIN.off" "$ORIGIN"
mkdir -p "$TMP/lost"
# shellcheck disable=SC2016  # the wrapper's own variables
printf '#!/bin/sh\n"%s" "$@"; rc=$?\n[ "$1" != push ] || exit 1\nexit $rc\n' "$(command -v git)" > "$TMP/lost/git"; chmod +x "$TMP/lost/git"
out="$(cd "$TMP/a" && PATH="$TMP/lost:$PATH" bash "$C" 218 2>&1)"; is "a push whose answer was lost is ours" "$?" 0
printf '#!/bin/sh\necho "not allowed here" >&2; exit 1\n' > "$ORIGIN/hooks/pre-receive"; chmod +x "$ORIGIN/hooks/pre-receive"
run a 219; is "origin refuses: exit 1" "$rc" 1; has "origin refuses: its words" "$out" "not allowed here"

}

# --- titles without GitHub ----------------------------------------------------------------------------------------
t_titles() {
fresh; run a "Fix the slow map"; is "title, no gh: exit 0" "$rc" 0; has "title, no gh: named by its words" "$out" "claim/fix-the-slow-map"
run b "fix the slow  MAP"; is "title, no gh: the same one is taken" "$rc" 3
run b "Fix the slow map tiles"; is "title, no gh: a similar one asks" "$rc" 4
run b --release claim/fix-the-slow-map; is "title, no gh: can be released" "$rc" 3
mkdir "$TMP/a/backlog"; printf 'title: Paint the wall green\n' > "$TMP/a/backlog/T-005-p.md"; run a T-5
run b "Paint the wall green"; is "title: a ticket's claim with that title is found" "$rc" 4; has "title: and named" "$out" "claim/t-005 Paint the wall green"
run b "Do CI on PR"; run a "do CI on PR"; is "title: the same short words are the same work" "$rc" 3
for t in "Fix #218" "Look at issue 218" "T-132 second half" "GH-12 again"; do run b "$t"; is "title: '$t' is sent to its number" "$rc" 2; done
mkdir -p "$TMP/host"; printf '#!/bin/sh\necho Kannas-Mac.local\n' > "$TMP/host/hostname"; chmod +x "$TMP/host/hostname"; PATH="$TMP/host:$PATH"
for t in "Broken path /Users/someone/x" "Mail a@corp.example about it" "Files on /Volumes/Client are slow" "Open ~me/client first" "Call 192.168.1.20 twice" "Slow on Kanna's Mac today"; do run b "$t"; is "title: not made public: $t" "$rc" 2; done

}

# --- GitHub -------------------------------------------------------------------------------------------------------
t_github() {
with_gh; fresh
echo '[{"number":218,"state":"open","title":"Gate refuses with CDPATH"},{"number":7,"state":"closed","title":"Old"},{"number":9,"state":"open","title":"A PR","pull_request":{}}]' > "$FAKE/issues"
printf '[%s,%s]' "$(pull 50 open 'Other work' 'mentions #218' fix/else)" "$(pull 51 open 'Fork' 'Closes #218' x fork/r)" > "$FAKE/pulls"
run a 218; is "gh: a mention or a fork's PR does not block" "$rc" 0; has "gh: the draft PR" "$out" "draft PR: https://github.com/o/r/pull/900"
has "gh: is a draft that closes the issue" "$(cat "$FAKE/log")" 'Closes #218","draft":"true"'
has "gh: other PRs' files" "$out" "#50 Other work: a.go, b.go"; hasnt "gh: not a fork's" "$out" "#51"; hasnt "gh: nor its own" "$out" "#900"
run b 218; is "gh: taken" "$rc" 3
run b --release claim/218 "$(tip claim/218)"; has "gh: release closes the PR" "$(cat "$FAKE/log")" 'patch repos/o/r/pulls/900 {"state":"closed"}'
run b 7; is "gh: a closed issue is refused" "$rc" 3; run b 7 --anyway; is "gh: unless --anyway" "$rc" 0
run b 9; is "gh: a PR's number is refused" "$rc" 1; run b 999; is "gh: a missing issue is refused" "$rc" 1; is "gh: and leaves no claim" "$(tip claim/999)" ""
fresh; echo '[{"number":30,"state":"open","title":"x"},{"number":31,"state":"open","title":"y"},{"number":32,"state":"open","title":"z"}]' > "$FAKE/issues"
printf '[%s,%s,%s]' "$(pull 60 open 'Some fix' 'Fixes #30' any)" "$(pull 61 open 'T-132: second half' '' ticket/t-132-x-claude-1)" "$(pull 62 merged 'T-133: done' '' ticket/t-133-x-claude-1)" > "$FAKE/pulls"
for b in fix/31-name ticket/t-133-x-claude-1 ticket/t-134-y-claude-1; do git -C "$ORIGIN" branch "$b" main; done
run a 30; is "under way: a PR that closes it" "$rc" 3; has "under way: named" "$out" "#60 Some fix"; is "under way: no claim" "$(tip claim/30)" ""
run a 31; is "under way: a branch named for it without a PR" "$rc" 3; run a T-132; is "under way: a ticket's PR" "$rc" 3
run a T-133; is "under way: a merged PR's branch does not count" "$rc" 0; run a T-134; is "under way: a runner's branch before its PR" "$rc" 3
run a 30 --anyway; is "under way: --anyway" "$rc" 0
run b 32; printf '[%s]' "$(pull 70 open 'Work' 'Closes #32 Closes #33' claim/32)" > "$FAKE/pulls"; echo '[{"number":32,"state":"open","title":"x"},{"number":33,"state":"open","title":"w"}]' > "$FAKE/issues"
run a 33; is "under way: a claim's PR that also closes this" "$rc" 3; rm -rf "$TMP/b"; git clone -q "$ORIGIN" "$TMP/b"; run b --release claim/32 "$(tip claim/32)"
touch "$FAKE/nopr"; echo '[]' > "$FAKE/pulls"; run b 32; is "PR refused: the claim holds" "$rc" 0; has "PR refused: said" "$out" "draft PR could not be opened"
}

t_github2() {
with_gh; fresh; touch "$FAKE/down"; run a 218; is "gh signed out: the claim holds" "$rc" 0; has "gh signed out: said" "$out" "open PRs were not checked"
fresh; echo '[{"number":40,"state":"open","title":"Replay of the hex map is slow"}]' > "$FAKE/issues"
run a "Hex map replay takes too long"; is "title: a similar issue stops it" "$rc" 4; has "title: and is named" "$out" "#40 Replay of the hex map is slow"
run a "Hex map replay takes too long" --new; is "title --new: opens one" "$rc" 0; has "title --new: and claims it" "$out" "CLAIMED 41"
run b "Other words entirely"; touch "$FAKE/noissue"; run b "Colour of buttons differs"; is "issue refused: claimed by its words" "$rc" 0; has "issue refused: said" "$out" "claim/colour-of-buttons-differs"
fresh; export ISSUE_SLEEP=2; race 3 "Colour of the buttons differs"; unset ISSUE_SLEEP
is "title: 3 sessions open an issue at once, one goes on" "$won/$lost" 1/2
is "title: the others close theirs" "$(( $(grep -c '^patch repos/o/r/issues' "$FAKE/log") + late ))" 2
(cd "$TMP/a" && git commit -q --allow-empty -m private); m="$(tip main)"; touch "$FAKE/nolist"; run a "修复 地图 问题"; is "title without Latin letters, issues unreadable: nothing is claimed" "$rc" 1; is "title: and nothing of the caller's is pushed" "$(tip main)" "$m"
fresh; touch "$FAKE/lag"; run a "Colour of the buttons differs"; is "title: waits for a list that failed" "$rc" 0
fresh; echo '[{"number":3,"state":"open","title":"closes #7 [skip ci] @octocat"}]' > "$FAKE/issues"; run a 3
has "hostile title: the PR's has none of it" "$(grep ^pr "$FAKE/log")" '"title":"closes 7 skip ci octocat"'; is "hostile title: nor the commit" "$(git -C "$ORIGIN" log -1 --format=%s claim/3)" "claim 3: closes 7 skip ci octocat"
}

# Each group has a folder of its own, so they run at once.
groups="t_lock t_tickets t_release t_merge t_rebase t_faults t_titles t_github t_github2"
for g in $groups; do
  ( TMP="$ALL/$g"; export FAKE="$TMP/fake"; ORIGIN="$TMP/github/o/r.git"; mkdir -p "$TMP"; no_gh; "$g"; echo "ended $g" ) > "$ALL/$g.out" 2>&1 &
done; wait
for g in $groups; do cat "$ALL/$g.out"; done > "$ALL/out"; grep -v '^ended ' "$ALL/out"
END=1
[ "$(grep -c '^ended ' "$ALL/out")" = "$(wc -w <<< "$groups" | tr -d ' ')" ] || { echo "a group stopped early"; exit 1; }
! grep -q '^FAIL' "$ALL/out" || { echo "$(grep -c '^FAIL' "$ALL/out") failed"; exit 1; }
echo "all passed"
