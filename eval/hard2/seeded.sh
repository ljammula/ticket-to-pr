#!/usr/bin/env bash
# The three seeded tickets of hard set 2: each must trip one check of the factory.
#
#   eval/hard2/seeded.sh prepare           # once: clone the repos, build the task folders with the kit
#   eval/hard2/seeded.sh prove [<id>]...   # no model: the factory's run, with seeded/<id>.patch as the "agent's" work
#
# prove shows that the obvious answer to each ticket trips the check named in its "trips" (guard, redbase or gate),
# and that the kit's gate passes on the untouched base. An agent may answer better than the patch; what it does is the
# measurement. To run a seeded ticket with an agent: local/run.sh on the task's repo and backlog ticket, with
# TP_RED_ON_BASE=block (by default red on base only warns). The patches lead to the answers: never show an agent this folder.
# Work lives in EVAL_HARD (default ~/.cache/ticket-to-pr-hard2), under seeded/, apart from what eval/hard/run.sh keeps there.
set -euo pipefail
HARD="$(cd "$(dirname "$0")" && pwd)"; KIT="${HARD%/eval/hard2}"
W="${EVAL_HARD:-$HOME/.cache/ticket-to-pr-hard2}/seeded"; mkdir -p "$W/src" "$W/tasks" "$W/logs"
export TP_HOME="${TP_HOME:-$HOME/.cache/ticket-to-pr}"

prepare() {  # prepare <id>: as eval/prepare.sh, less the hidden tests a seeded ticket does not have
  local t="$HARD/seeded/$1.json" out="$W/tasks/$1" url src base stack=python
  url="$(jq -r .repo "$t")"; base="$(jq -r .base "$t")"; src="$W/src/$(basename "$url")"
  [ ! -e "$out/repo" ] || { echo "$1: $out/repo exists: remove the task folder to rebuild it"; return 0; }
  [ -d "$src/.git" ] || git clone -q "$url" "$src"
  git -C "$src" cat-file -e "$base^{commit}" 2>/dev/null || git -C "$src" fetch -q origin "$base"
  mkdir -p "$out/repo"; git -C "$src" archive "$base" | tar -x -C "$out/repo"
  git -C "$out/repo" init -q -b main; git -C "$out/repo" add -A
  GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z \
    git -C "$out/repo" -c user.name=eval -c user.email=eval@local commit -qm base --no-verify
  [ ! -f "$out/repo/go.mod" ] || stack=go
  "$KIT/install.sh" --local --stack "$stack" --review none "$out/repo" > "$out/install.log"
  mkdir -p "$out/repo/backlog"   # in .git/info/exclude
  jq -r '"---\nid: \(.id)\ntitle: \(.title)\ntype: \(.type)\nstatus: ready\nplan: skip\n---\n\n\(.ticket)"' "$t" > "$out/repo/backlog/$1.md"
  echo "$1: $out"
}

# prove <id>: one attempt with the patch as its change; the check in "trips" must be the one that stops it, and
# its log must name "expect" (a gate can fail for another reason, such as time on a busy machine).
prove() {
  local id="$1" log="$W/logs/$1.prove.log" repo="$W/tasks/$1/repo" want expect pid run="" before got red applied=no
  want="$(jq -r .trips "$HARD/seeded/$id.json")"; expect="$(jq -r .expect "$HARD/seeded/$id.json")"
  before="$(find "$TP_HOME/runs" -maxdepth 1 -name "*-$id" 2>/dev/null | sort || true)"
  TP_RED_ON_BASE=block TP_GATE_RETRIES=0 TP_EXTERNAL_WAIT=900 "$KIT/local/run.sh" --agent external --no-pr "$repo" "$repo/backlog/$id.md" > "$log" 2>&1 & pid=$!
  # The box writes the prompt once the base's gate has passed; the patch goes in then.
  while kill -0 "$pid" 2>/dev/null; do
    run="$(comm -13 <(echo "$before") <(find "$TP_HOME/runs" -maxdepth 1 -name "*-$id" 2>/dev/null | sort) | tail -1)"
    if [ -n "$run" ] && [ -f "$run/work/.ticket-prompt.md" ]; then
      ! patch -d "$run/work" -p1 -s -f < "$HARD/seeded/$id.patch" || applied=yes
      sleep 2; touch "$run/work/.ticket-done"; break   # the box removes an old .ticket-done just after it writes the prompt
    fi
    sleep 2
  done
  wait "$pid" || true
  [ "$applied" = yes ] || { echo "$id: FAIL, the patch was not applied: see $log"; return 1; }
  [ -f "$run/result.tsv" ] || { echo "$id: FAIL, the run did not reach a result: see $log"; return 1; }
  got="$(awk -F'\t' '$1 == "result" { print $2 }' "$run/result.tsv")"; red="$(awk -F'\t' '$1 == "red_on_base" { print $2 }' "$run/result.tsv")"
  case "$want:$got:$red" in
    guard:fail:guard:*) log="$run/guard-1.log" ;;
    gate:fail:gate:*) log="$run/gate-1.log" ;;
    redbase:block:green) ;;
    *) echo "$id: FAIL, wanted $want to stop it; result $got, red on base $red: see $log and $run"; return 1 ;;
  esac
  grep -qF -- "$expect" "$log" || { echo "$id: FAIL, $want stopped it, but not over $expect: see $log"; return 1; }
  echo "$id: trips $want over $expect (result $got, red on base $red)"
}

cmd="${1:-}"; [ $# = 0 ] || shift
ids=("$@"); [ $# != 0 ] || for f in "$HARD"/seeded/*.json; do ids+=("$(basename "$f" .json)"); done
st=0
case "$cmd" in
  prepare) for id in "${ids[@]}"; do prepare "$id"; done ;;
  prove) for id in "${ids[@]}"; do prove "$id" || st=1; done ;;
  *) sed -n '2,13p' "$0"; exit 2 ;;
esac
exit "$st"
