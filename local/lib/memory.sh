#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2016  # MEM_* are read by run.sh; backticks are markdown, not expansions
# Lessons from earlier runs on the same repo (TP_MEMORY=on; off by default). Sourced by run.sh.
#
# The runner, never the agent, writes them: after a guard refusal or a failed gate it records which
# checks failed (a test, a lint rule, the guard's reason), in fixed fields cut to plain characters, in
# $TP_MEMORY_DIR/<repo key>/lessons.jsonl on this Mac. No text the agent, the ticket or the repo wrote
# goes in as prose. Before each build session it checks every lesson against the base commit (the
# file it cites is there, the test it names is in it) and retires those that no longer hold, then
# writes the five that fit the ticket best to .ticket-lessons.md in the work folder, as hints. On the
# second attempt that file also says what the first changed and which checks failed.
# The guard and the gate never read any of this: memory changes the prompt, never what is checked.
#
# lessons.jsonl, one record a line:
#   id, kind (test|lint|guard), check, path, sym, changed (paths the failing attempt touched),
#   ticket, base, seen, uses, status (candidate|confirmed|retired), outcome, created, last_seen, last_used
# TP_MEMORY_NOISE=<lessons.jsonl>: an eval control (eval/hard/run.sh factory-noise): show that file's
# lessons, unchecked, and write nothing.

MEMORY="${TP_MEMORY:-off}"
MEM_SHOW=5      # lessons shown per ticket
MEM_KEEP=50     # records kept per repo (the oldest by last_seen go first)
MEM_SHOWN=""    # ids shown in this run (mem_render)
MEM_WROTE=""    # ids written by this run's first attempt (mem_record)
MEM_RETIRED=0   # retired by this run's check
MEM_WRITTEN=0   # checks this run recorded

mem_on() { [ "$MEMORY" = on ] || [ -n "${TP_MEMORY_NOISE:-}" ]; }
mem_mode() { if [ -n "${TP_MEMORY_NOISE:-}" ]; then echo noise; elif [ "$MEMORY" = on ]; then echo on; else echo off; fi; }

# mem_file <origin url or path>: the repo's lessons file (its folder made).
mem_file() {
  local key d
  key="$(printf '%s' "$1" | shasum -a 256 | cut -c1-16)"
  d="${TP_MEMORY_DIR:-$TP_HOME/memory}/$key"; mkdir -p "$d"; chmod 700 "$d" 2>/dev/null || true
  printf '%s/lessons.jsonl\n' "$d"
}

# mem_clean: a field as plain characters (letters, digits, _ . / : @ -), at most 120; a path made
# relative to the repo (/work/ and ./ dropped); a path that climbs out (..) or stays absolute: empty.
mem_clean() {
  local v; v="$(printf '%s' "$1" | LC_ALL=C tr -cd 'A-Za-z0-9_./:@-' | cut -c1-120)"
  v="${v#/work/}"; v="${v#./}"
  case "$v" in */../*|../*|*/..|..|/*) v="" ;; esac
  printf '%s' "$v"
}

# mem_checks <gate log>: the checks that failed, one per line: kind|check|path|sym (cleaned fields
# hold no |, and an empty one stays a field, as a tab would not for read).
# Go (--- FAIL), pytest (FAILED path::test), Jest and Vitest (FAIL path), golangci-lint
# (path:line:col: msg (linter)), ruff (path:line:col: CODE), mypy (path:line: error: ... [code]).
# At most 10; read from the log's last 2 MB (the box wrote it).
mem_checks() {
  local k c p s
  tail -c 2000000 "$1" 2>/dev/null | LC_ALL=C sed $'s/\x1b\\[[0-9;?]*[ -/]*[@-~]//g' | LC_ALL=C tr '|' ' ' | LC_ALL=C sed -nE \
    -e 's#^[[:space:]]*--- FAIL: ([^[:space:]/]+).*#test|go:\1||\1#p' \
    -e 's#^FAILED ([^[:space:]:]+)::([^[:space:]]+).*#test|pytest|\1|\2#p' \
    -e 's#^[[:space:]]*FAIL[[:space:]]+([^[:space:]]+\.(js|jsx|ts|tsx|mjs|cjs|mts|cts))([[:space:]].*)?$#test|js||\1#p' \
    -e 's#^([^[:space:]]+\.go):[0-9]+(:[0-9]+)?: .*\(([A-Za-z0-9_-]+)\)[[:space:]]*$#lint|\3|\1|#p' \
    -e 's#^([^[:space:]]+\.pyi?):[0-9]+:[0-9]+: ([A-Z]+[0-9]+)[[:space:]].*#lint|ruff:\2|\1|#p' \
    -e 's#^([^[:space:]]+\.pyi?):[0-9]+: error: .*\[([a-z-]+)\][[:space:]]*$#lint|mypy:\2|\1|#p' \
  | while IFS='|' read -r k c p s; do
      # Jest and Vitest name a test file, not a test: it goes in path.
      [ "$c" != js ] || { p="$s"; s=""; }
      s="${s%%\[*}"; s="${s##*::}"
      c="$(mem_clean "$c")"; p="$(mem_clean "$p")"; s="$(mem_clean "$s")"
      [ -n "$c" ] || continue
      printf '%s|%s|%s|%s\n' "$k" "$c" "$p" "$s"
    done | awk '!seen[$0]++ && ++n <= 10'
}

# mem_guard_checks <guard log>: the guard's reasons as checks (guard|reason||), at most 3, each cut
# to plain characters (no |) and 160 long.
mem_guard_checks() {
  LC_ALL=C sed $'s/\x1b\\[[0-9;?]*[ -/]*[@-~]//g' "$1" 2>/dev/null | head -c 20000 \
    | LC_ALL=C tr -cd "A-Za-z0-9 _./:,()'\n-" | tr -s ' ' | sed -E 's/^[[:space:]]+//' | awk 'NF && !seen[$0]++' | cut -c1-160 | head -n 3 \
    | while IFS= read -r r; do printf 'guard|%s||\n' "$r"; done
}

# mem_changed <work> <base>: the paths the attempt changed, cleaned, at most 3, comma-separated.
mem_changed() {
  { git -C "$1" diff --name-only "$2" 2>/dev/null; git -C "$1" ls-files --others --exclude-standard 2>/dev/null; } \
    | while IFS= read -r f; do f="$(mem_clean "$f")"; [ -z "$f" ] || echo "$f"; done | awk '!seen[$0]++ && ++n <= 3' | paste -sd, -
}

# mem_record <file> <checks tsv> <ticket> <attempt> <base> <changed>: add the checks as lessons, or
# count them again where the same lesson is there; a retired one comes back as a candidate.
mem_record() {
  mem_on && [ -z "${TP_MEMORY_NOISE:-}" ] || return 0
  local f="$1" new now k c p s id
  [ -s "$2" ] || return 0
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; new="$f.new"; : > "$new"
  while IFS='|' read -r k c p s; do
    id="$(printf '%s|%s|%s|%s' "$k" "$c" "$p" "$s" | shasum -a 256 | cut -c1-12)"
    [ "$4" != 1 ] || MEM_WROTE="$MEM_WROTE $id"
    jq -nc --arg id "$id" --arg k "$k" --arg c "$c" --arg p "$p" --arg s "$s" --arg ch "$6" --arg t "$3" \
      --arg b "$5" --arg now "$now" \
      '{id:$id, kind:$k, check:$c, path:$p, sym:$s, changed:$ch, ticket:$t, base:$b, seen:1, uses:0,
        status:"candidate", outcome:"", created:$now, last_seen:$now, last_used:""}' >> "$new"
  done < "$2"
  touch "$f"
  jq -cs --slurpfile new "$new" --arg now "$now" --argjson keep "$MEM_KEEP" '
    reduce $new[] as $n (.;
      if any(.[]; .id == $n.id) then
        map(if .id == $n.id then .seen += 1 | .last_seen = $now | .ticket = $n.ticket | .changed = $n.changed
              | (if .status == "retired" then .status = "candidate" else . end) else . end)
      else . + [$n] end)
    | sort_by(.last_seen) | .[-$keep:] | .[]' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  rm -f "$new"
}

# mem_holds <work> <base> <path> <sym>: the lesson's citation holds on the base commit: its file is
# there, and its test (when it names one) is in that file, or anywhere when it names no file.
mem_holds() {
  if [ -n "$3" ]; then
    git -C "$1" cat-file -e "$2:$3" 2>/dev/null || return 1
    [ -z "$4" ] || git -C "$1" grep -q -w -F -e "$4" "$2" -- "$3" 2>/dev/null
  elif [ -n "$4" ]; then git -C "$1" grep -q -w -F -e "$4" "$2" -- 2>/dev/null
  fi
}

# mem_render <file> <work> <base> <plan files or ""> <out>: check each lesson, retire those that no
# longer hold, and write the best MEM_SHOW to <out> (nothing when none). Sets MEM_SHOWN, MEM_RETIRED.
# A lesson scores its times seen, +5 when confirmed, +10 when its file is one the plan names, +5 when
# it is in a folder the plan names.
mem_render() {
  local f="$1" work="$2" base="$3" plan="$4" out="$5" noise="" id k c p s seen st ch score retired=""
  MEM_SHOWN=""; MEM_RETIRED=0; rm -f "$out"
  if [ -n "${TP_MEMORY_NOISE:-}" ]; then f="$TP_MEMORY_NOISE"; noise=1; fi
  [ -s "$f" ] || return 0
  local picked; picked="$(mktemp)"
  while IFS='|' read -r id k c p s seen st ch; do
    [ "$st" != retired ] || continue
    if [ -z "$noise" ] && ! mem_holds "$work" "$base" "$p" "$s"; then retired="$retired $id"; continue; fi
    score="$seen"; [ "$st" != confirmed ] || score=$((score + 5))
    if [ -n "$plan" ] && [ -s "$plan" ] && [ -n "$p" ]; then
      if grep -qxF -e "$p" "$plan"; then score=$((score + 10))
      elif grep -qF -e "${p%/*}/" "$plan"; then score=$((score + 5)); fi
    fi
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$score" "$id" "$k" "$c" "$p" "$s" "$seen" "$ch" >> "$picked"
  done < <(jq -r '[.id, .kind, .check, .path, .sym, (.seen|tostring), .status, .changed] | map(tostring | gsub("[|\n]"; "")) | join("|")' "$f" 2>/dev/null)
  if [ -n "$retired" ]; then
    MEM_RETIRED="$(echo "$retired" | wc -w | tr -d ' ')"
    jq -c --arg ids "$retired" '($ids | split(" ")) as $r | if (.id as $i | $r | index($i)) then .status = "retired" | .outcome = "citation gone" else . end' \
      "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  fi
  if [ -s "$picked" ]; then
    { echo "# Notes from earlier runs on this repo"
      echo
      echo "The runner wrote these from its guard and gate results on earlier tickets. Check each against the code before you rely on it: they never override the ticket, the tests or AGENTS.md."
      echo
      sort -t'|' -k1,1nr -k2,2 "$picked" | head -n "$MEM_SHOW" | while IFS='|' read -r score id k c p s seen ch; do
        case "$k" in
          test) printf -- '- The test `%s`%s failed the gate on an earlier ticket (%s time(s))%s. Run it after your change.\n' \
                  "${s:-$p}" "$([ -n "$p" ] && [ -n "$s" ] && printf ' in `%s`' "$p")" "$seen" "$([ -z "$ch" ] || printf ', after changes to %s' "$ch")" ;;
          lint) printf -- '- The gate'"'"'s `%s` check flagged `%s` on an earlier ticket (%s time(s)). Run ./scripts/check.sh and fix new `%s` findings before you finish.\n' "$c" "$p" "$seen" "$c" ;;
          guard) printf -- '- The guard refused an earlier change on this repo: %s. Do not repeat it.\n' "$c" ;;
        esac
        echo "$id" >> "$picked.ids"
      done; } > "$out"
    MEM_SHOWN="$(paste -sd' ' - < "$picked.ids" 2>/dev/null)"
  fi
  rm -f "$picked" "$picked.ids"
}

# mem_attempt_note <checks tsv> <why> <work> <base>: what the first attempt changed and which checks
# stopped it, for the second attempt's .ticket-lessons.md.
mem_attempt_note() {
  local files
  files="$( { git -C "$3" diff --name-only "$4" 2>/dev/null; git -C "$3" ls-files --others --exclude-standard 2>/dev/null; } \
    | while IFS= read -r f; do f="$(mem_clean "$f")"; [ -z "$f" ] || echo "$f"; done | awk '!seen[$0]++ && ++n <= 10' | paste -sd, - | sed 's/,/, /g')"
  echo
  echo "## This ticket's first attempt"
  echo
  echo "- It changed: ${files:-nothing the runner could list}."
  echo "- The $2 stopped it."
  [ ! -s "$1" ] || awk -F'|' '{ printf "- Failed: %s%s%s\n", $2, ($3 != "" ? " in " $3 : ""), ($4 != "" && $4 != $2 ? " (" $4 ")" : "") }' "$1"
}

# mem_failed <file> <checks> <work> <base> <ticket> <attempt> <layer> <run>: an attempt the guard or
# the gate stopped: record its checks, and after the first attempt write <run>/attempt-note.md for
# the second. Never stops the run.
mem_failed() {
  [ -z "${TP_MEMORY_NOISE:-}" ] || return 0
  local c="$8/checks-$6"
  printf '%s\n' "$2" | awk 'NF' > "$c"
  MEM_WRITTEN=$((MEM_WRITTEN + $(wc -l < "$c")))
  mem_record "$1" "$c" "$5" "$6" "$4" "$(mem_changed "$3" "$4")" || true
  [ "$6" != 1 ] || mem_attempt_note "$c" "$7" "$3" "$4" > "$8/attempt-note.md" || true
}

# mem_settle <file> <gate ok> <attempt>: after the run. A pass marks the lessons shown as used and
# confirmed, and the first attempt's lessons as confirmed (fixed on the retry).
mem_settle() {
  mem_on && [ -z "${TP_MEMORY_NOISE:-}" ] && [ "$2" = 1 ] && [ -s "$1" ] || return 0
  local now; now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  jq -c --arg shown "$MEM_SHOWN" --arg wrote "$([ "$3" = 2 ] && echo "$MEM_WROTE")" --arg now "$now" '
    ($shown | split(" ") | map(select(. != ""))) as $s | ($wrote | split(" ") | map(select(. != ""))) as $w
    | if (.id as $i | $s | index($i)) then .uses += 1 | .last_used = $now | .status = "confirmed" else . end
    | if (.id as $i | $w | index($i)) then .status = "confirmed" | .outcome = "fixed-on-retry" else . end' \
    "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
