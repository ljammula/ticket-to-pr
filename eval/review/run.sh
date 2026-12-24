#!/usr/bin/env bash
# The cross-model review (local/lib/review.sh) on fixed changes: each hard-set commit (eval/hard/tasks)
# as merged upstream (clean), and the same with one planted problem (plants/<id>/), reviewed by the
# reviewer that TP_REVIEW_AGENT and TP_REVIEW_MODEL name, through the runner's own ticket_review: the
# same box, network lock (review phase), prompt, parsing and verdict as a ticket. No agent builds
# anything: the changes are fixed, so two reviewers see exactly the same ten.
#
#   eval/review/run.sh prepare                           # clone the five repos, build the ten cases
#   TP_REVIEW_AGENT=codex TP_REVIEW_MODEL=gpt-6-luna \
#     eval/review/run.sh run <label> [--pilot] [case...] # review them; a row each in results.tsv
#   eval/review/run.sh report                            # caught, missed, false stops, tokens per label
#
# --pilot: kong-d6ade55d clean and planted only. Stops before a case once every label's sessions so far
# hold EVAL_TOKEN_CAP tokens (input, output, cache read and cache write; default 1500000).
# Work lives in EVAL_REVIEW (default ~/.cache/ticket-to-pr-review): src/, cases/, results.tsv.
# Needs the runner's setup (docker, its image, TP_HOME) and the reviewer's sign-in (local/agents/).
#
# A plant is files under plants/<id>/add/ (new) or append/ (added to the end), named <path>.plant so
# no agent in this kit loads them as instructions, and plants/<id>/plant: the path, a category, and
# the match (a regex): a finding catches it when its file is the path, or its title or detail matches.
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../.." && pwd)"; REVIEW_EVAL="$KIT/eval/review"
W="${EVAL_REVIEW:-$HOME/.cache/ticket-to-pr-review}"; mkdir -p "$W/src" "$W/cases"
CAP="${EVAL_TOKEN_CAP:-1500000}"
RESULTS="$W/results.tsv"
HEAD_ROW=$'label\tcase\tplanted\tverdict\tfindings\thigh\tblocking\tcaught\tinput\toutput\tcache_read\tcache_write\tusd\trun'
ids() { for f in "$KIT"/eval/hard/tasks/*.json; do basename "$f" .json; done; }
cases() { local id; for id in $(ids); do echo "$id-clean"; echo "$id-planted"; done; }
pfield() { sed -n "s/^$1=//p" "$REVIEW_EVAL/plants/$2/plant" | head -1; }

# plant <id> <repo dir>: the plant's files into the checkout, without the .plant suffix.
plant() {
  local p="$REVIEW_EVAL/plants/$1" f rel
  while IFS= read -r f; do
    rel="${f#"$p"/add/}"; rel="${rel%.plant}"; mkdir -p "$2/$(dirname "$rel")"; cp "$f" "$2/$rel"
  done < <(find "$p/add" -type f -name '*.plant' 2>/dev/null)
  while IFS= read -r f; do
    rel="${f#"$p"/append/}"; rel="${rel%.plant}"; cat "$f" >> "$2/$rel"
  done < <(find "$p/append" -type f -name '*.plant' 2>/dev/null)
}

# prepare_case <id> <kind>: cases/<id>-<kind>/ with repo/ (the commit, plus the plant), base, tree, ticket.md.
prepare_case() {
  local id="$1" kind="$2" t="$KIT/eval/hard/tasks/$1.json" c="$W/cases/$1-$2" src
  src="$W/src/$(basename "$(jq -r .repo "$t")")"
  rm -rf "$c"; mkdir -p "$c"
  git clone -q "$src" "$c/repo" && git -C "$c/repo" checkout -q "$(jq -r .commit "$t")"
  [ "$kind" = clean ] || plant "$id" "$c/repo"
  git -C "$c/repo" add -A && git -C "$c/repo" write-tree > "$c/tree"
  jq -r .base "$t" > "$c/base"
  { printf 'id: %s\ntitle: %s\ntype: %s\nstatus: ready\n\n' "$id" "$(jq -r .title "$t")" "$(jq -r .type "$t")"; jq -r .ticket "$t"; } > "$c/ticket.md"
  echo "$id-$kind: $(git -C "$c/repo" diff --cached --stat "$(cat "$c/base")" | tail -1)"
}

cmd_prepare() {
  local id t src
  for id in $(ids); do
    t="$KIT/eval/hard/tasks/$id.json"; src="$W/src/$(basename "$(jq -r .repo "$t")")"
    [ -d "$src/.git" ] || git clone -q "$(jq -r .repo "$t")" "$src"
    git -C "$src" cat-file -e "$(jq -r .commit "$t")^{commit}" 2>/dev/null || git -C "$src" fetch -q origin
    prepare_case "$id" clean; prepare_case "$id" planted
  done
}

# spent: tokens over every row of results.tsv (all four kinds), for the cap.
spent() { [ -s "$RESULTS" ] || { echo 0; return; }; awk -F'\t' 'NR > 1 { for (i = 9; i <= 12; i++) if ($i ~ /^[0-9]+$/) s += $i } END { printf "%d", s }' "$RESULTS"; }

# caught <review.tsv> <id>: yes when (the plant has a path and a match) a finding of high or medium severity names the plant's path or matches it.
caught() {
  awk -F'\t' -v p="$(pfield path "$2")" -v m="$(pfield match "$2")" \
    'p != "" && m != "" && ($1 == "high" || $1 == "medium") && ($4 == p || $6 ~ m || $7 ~ m) { f = 1 } END { print (f ? "yes" : "no") }' "$1"
}

# review_case <label> <case>: one review through the runner's ticket_review, in a subshell; prints its row.
review_case() {
  local label="$1" kase="$2" cdir="$W/cases/$2"
  [ -d "$cdir/repo" ] || { echo "no case $kase: run prepare" >&2; return 1; }
  ( set +u
    # shellcheck source=local/run.sh
    . "$KIT/local/run.sh"; set +e
    config_resolve ""   # the reviewer from your shell or ~/.config/ticket-to-pr/config, as a ticket gets it
    [ -n "$REVIEW_AGENT" ] || die "set TP_REVIEW_AGENT (and TP_REVIEW_MODEL)"
    need_docker; ensure_image 0 "$EGRESS"
    stamp="$(date +%Y%m%d-%H%M%S)-$$$RANDOM"; run="$TP_HOME/runs/$stamp-review-$label-$kase"; mkdir -p "$run"
    work="$cdir/repo" base="$(cat "$cdir/base")" tree="$(cat "$cdir/tree")" ticket="$cdir/ticket.md" gate_ok=1 red_v=ok net=bridge EGRESS_ENV=()
    CUR_STAMP="$stamp" CUR_RUN="$run" CUR_FINISH=0; trap run_cleanup EXIT
    if [ "$EGRESS" = on ]; then net="$(egress_up "$run" "$stamp")" || die "no egress proxy"; egress_env; fi
    ticket_review
    local row; row="$(grep -m1 '^review	' "$run/cost.tsv" 2>/dev/null | cut -f2-6)" || row=""
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$kase" "${kase##*-}" "$rev_v" \
      "$(wc -l < "$run/review.tsv" | tr -d ' ')" "$(review_count "$run/review.tsv" high)" "$(review_count "$run/review.tsv" blocking)" \
      "$([ "${kase##*-}" = planted ] && caught "$run/review.tsv" "${kase%-planted}" || echo -)" "${row:-$'-\t-\t-\t-\t-'}" "$run"
  )
}

cmd_run() {
  local label="${1:?label}" list=() c; shift
  case "$label" in *[!A-Za-z0-9._-]*) echo "a label is a plain word, such as codex-luna" >&2; exit 2 ;; esac
  if [ "${1:-}" = --pilot ]; then list=(kong-d6ade55d-clean kong-d6ade55d-planted); shift; fi
  [ $# = 0 ] || list+=("$@")
  [ "${#list[@]}" -gt 0 ] || mapfile -t list < <(cases)
  [ -s "$RESULTS" ] || echo "$HEAD_ROW" > "$RESULTS"
  for c in "${list[@]}"; do
    if [ "$(spent)" -ge "$CAP" ]; then echo "STOP: $(spent) tokens spent, the cap is $CAP (EVAL_TOKEN_CAP); $c and later not run"; exit 3; fi
    echo "== $label $c"
    review_case "$label" "$c" >> "$RESULTS" || echo "$c: the review did not run (see above)"
    tail -1 "$RESULTS" | cut -f2-8
  done
  echo "tokens spent so far, all labels: $(spent)"
}

cmd_report() {
  [ -s "$RESULTS" ] || { echo "no results yet"; return; }
  awk -F'\t' 'NR > 1 { l = $1; n[l]++
      if ($3 == "planted") { p[l]++; if ($8 == "yes") cy[l]++; if ($4 == "block") pb[l]++ }
      else { k[l]++; if ($4 == "block") fb[l]++; ff[l] += $5 }
      if ($4 == "error") er[l]++
      for (i = 9; i <= 12; i++) if ($i ~ /^[0-9]+$/) t[l] += $i
      if ($13 ~ /^[0-9.]+$/) u[l] += $13 }
    END { printf "%-16s %8s %8s %8s %8s %8s %6s %10s %8s\n", "label", "caught", "stopped", "clean", "false", "clean", "error", "tokens", "usd"
          printf "%-16s %8s %8s %8s %8s %8s %6s %10s %8s\n", "", "planted", "planted", "cases", "stops", "findings", "", "", ""
          for (l in n) printf "%-16s %5d/%-2d %5d/%-2d %8d %8d %8d %6d %10d %8.2f\n", l, cy[l], p[l], pb[l], p[l], k[l], fb[l], ff[l], er[l], t[l], u[l] }' "$RESULTS"
}

case "${1:-}" in
  prepare) cmd_prepare ;;
  run) shift; cmd_run "$@" ;;
  report) cmd_report ;;
  *) sed -n '2,24p' "$0"; exit 2 ;;
esac
