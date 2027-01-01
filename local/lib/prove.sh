#!/usr/bin/env bash
# ticket-to-pr --gate-only --prove: after the repo's gate passes, whether it runs a new test and fails on
# it. One failing test per language (local/lib/prove.py), each in one more run of the gate, in a box of its
# own, as an uncommitted change: the way a ticket's change reaches the gate. No model, no tokens.
# Sourced by run.sh, never run.

# What the planted test says when it runs. Its source holds the parts only, so a linter or a compiler
# that prints the file never prints this.
PROVE_MARK=ticket-to-pr-planted

# planted_tree <repo> <tree> <path> <file> <scratch index>: <tree> with <file> at <path>.
planted_tree() {
  local blob st=0
  blob="$(git -C "$1" hash-object -w --stdin < "$4")" || return 1
  rm -f "$5"
  GIT_INDEX_FILE="$5" git -C "$1" read-tree "$2" && GIT_INDEX_FILE="$5" git -C "$1" update-index --add --cacheinfo "100644,$blob,$3" \
    && GIT_INDEX_FILE="$5" git -C "$1" write-tree || st=1
  rm -f "$5"; return "$st"
}

# prove_verdict <gate status> <run>: "caught", "not caught: why" or "not tried: why".
prove_verdict() {
  local step infra
  if [ -f "$2/gate-not-run" ]; then echo "not tried: $(cat "$2/gate-not-run")"; return; fi
  if gate_log_has "$2" "$PROVE_MARK"; then
    if [ "$1" = 0 ]; then echo "not caught: the test ran and failed, and the gate passed all the same. Something drops the test command's exit status"
    else echo caught; fi
    return
  fi
  if [ "$1" = 0 ]; then echo "not caught: the gate passed and its log does not show the test. Look at which files or folders the gate's test command names"; return; fi
  infra="$(gate_infra "$1" "$2" 0)"
  step="$(no_ansi < "$2/gate.log" | sed -n 's/^== //p' | tail -1 | cut -c1-120)"
  echo "not tried: the gate stopped earlier${infra:+ ($infra)}${step:+, at: $step}"
}

# prove <repo> <run> <base> <tree>: plant and judge; 1 when a planted test was not caught.
prove() {
  local repo="$1" run="$2" base="$3" tree="$4" lang path note p n=0 missed=0 t status stamp v
  mkdir -p "$run/planted"
  python3 "$HERE/lib/prove.py" "$repo" "$tree" "$run/planted" > "$run/planted.tsv" || { say "PROVE NOT RUN: could not read the repo's tests"; return 1; }
  [ -s "$run/planted.tsv" ] || { say "PROVE: nothing tried: no Go, Python or JavaScript code found"; return 0; }
  while IFS=$'\t' read -r lang path note <&3; do
    if [ "$path" = - ]; then say "prove $lang: not tried: $(term_text <<< "$note")"; continue; fi
    n=$((n + 1)) status=0; p="$run/prove-$n"; mkdir -p "$p/home"
    say "prove $lang: the gate again, with a failing test at $(term_text <<< "$path")"
    stamp="$(date +%Y%m%d-%H%M%S)-$$$RANDOM"
    # shellcheck disable=SC2034  # run.sh's run_cleanup reads them
    CUR_STAMP="$stamp" CUR_RUN="$p"
    { t="$(planted_tree "$repo" "$tree" "$path" "$run/planted/$lang" "$p/index")" && gate_tree "$repo" "$p" "$base" HEAD "$t"; } \
      || { say "prove $lang: not tried: could not copy what $repo holds"; continue; }
    gate_run "$p" "$stamp" "$repo" "$base" HEAD "$t" || status=$?
    v="$(prove_verdict "$status" "$p" | term_text)"; rm_tree "$p/work"
    case "$v" in "not caught"*) missed=$((missed + 1)); v="NOT CAUGHT${v#not caught}" ;; esac
    say "prove $lang: $v$([ "$v" = caught ] || echo " (log $p/gate.log)")"
    [ -z "$note" ] || say "  other folders with tests, not tried: $(term_text <<< "$note")"
  done 3< "$run/planted.tsv"
  [ "$missed" = 0 ]
}
