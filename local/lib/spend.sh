#!/usr/bin/env bash
# Model spend: what each agent session cost, as the agent's CLI reports it (the plug-in's optional
# agent_usage, local/agents/README.md), kept in <run>/cost.tsv. Tracked, never a limit. The figures
# come from what the box printed, so only plain numbers are kept; anything else reads as "-", and a
# session whose CLI reported nothing as not reported. Sourced by run.sh and eval/score.sh.
#
# cost.tsv: step input output cache_read cache_write usd reported, one row per agent session
# (plan, plan-revise, agent-1, agent-2) and a last row, total, whose reported is "<k> of <n>".
#   input: tokens not read from or written to the prompt cache; usd: dollars, where the CLI says.
#   reported: yes; no (the CLI printed no figures); ended (the session hit its time limit or was
#   killed before the CLI printed them); none (the plug-in has no agent_usage: an external agent).
# A build of a saved plan starts with the plan's sessions, their step marked saved: (saved:plan).

SPEND_HEAD=$'step\tinput\toutput\tcache_read\tcache_write\tusd\treported'

# spend_clean: agent_usage's line on stdin (input output cache_read cache_write usd, tab-separated)
# as five fields, each a plain non-negative number or "-" (a field missing, a word, a sign, 1e300).
spend_clean() {
  awk -F'\t' 'NR == 1 { for (i = 1; i <= 5; i++) { v = $i
      if (v !~ /^[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$/ || v + 0 > 1e12) v = "-"
      else v = sprintf(i < 5 ? "%.0f" : "%.6f", v)
      printf "%s%s", v, (i < 5 ? "\t" : "\n") } }
    END { if (NR == 0) print "-\t-\t-\t-\t-" }'
}

# spend_step <run> <step> [<home>] [<exit status>]: add the session's row to <run>/cost.tsv (its log
# is <run>/<step>.log) and write the total again. Never fails: a parse error is "not reported".
spend_step() {
  local f="$1/cost.tsv" u="" row
  models_step "$1" "$2"
  if declare -F agent_usage >/dev/null; then u="$(agent_usage "$1/$2.log" "${3:-}" 2>/dev/null | head -1)" || u=""; fi
  row="$(printf '%s\n' "$u" | spend_clean)" || row=$'-\t-\t-\t-\t-'
  case "$row" in *[0-9]*) row="$row	yes" ;;
    *) if ! declare -F agent_usage >/dev/null; then row="$row	none"
       else case "${4:-0}" in 124|137) row="$row	ended" ;; *) row="$row	no" ;; esac; fi ;;   # 124, 137: timeout's
  esac
  { [ -s "$f" ] && grep -v '^total	' "$f" || echo "$SPEND_HEAD"; printf '%s\t%s\n' "$2" "$row"; } > "$f.n" 2>/dev/null &&
    { cat "$f.n"; spend_total "$f.n"; } > "$f" 2>/dev/null
  rm -f "$f.n"; return 0
}

# What made a run, for result.tsv, so two runs can be told apart by more than the agent's name.
#
# model_plain <model>: a model's name as plain characters (mem_clean); "custom" for one that may name
# an account or a place on this machine (an ARN, a 12-digit account, a path).
model_plain() {
  case "$1" in arn:*|/*|~*|*..*|*[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]*) echo custom; return ;; esac
  mem_clean "$1"; echo
}

# models_step <run> <step>: the models the session's CLI names (the plug-in's optional agent_models)
# into <run>/models.tsv, step and model. The box wrote them, so they are cleaned. Never fails.
models_step() {
  local m
  declare -F agent_models >/dev/null && [ -f "$1/$2.log" ] || return 0
  { agent_models "$1/$2.log" 2>/dev/null || true; } | head -20 | while IFS= read -r m || [ -n "$m" ]; do
    m="$(model_plain "$m")"; [ -z "$m" ] || printf '%s\t%s\n' "$2" "$m"
  done >> "$1/models.tsv" 2>/dev/null || true
}

# models_used <run> <review 0|1>: the models the reviewer's sessions named (1) or every other session's
# (0): at most 3, sorted, with commas; unknown when none was named.
models_used() {
  local l
  l="$(awk -F'\t' -v r="$2" '($1 == "review") == (r == 1) { print $2 }' "$1/models.tsv" 2>/dev/null | LC_ALL=C sort -u | head -3 | paste -sd, -)" || l=""
  printf '%s' "${l:-unknown}"
}

# kit_version: the kit's commit, "-dirty" after it when its files have changes; unknown where the kit
# is not a git checkout of its own.
kit_version() {
  local d c s
  d="$(cd "$HERE/.." && pwd -P)" || d=""
  if [ -n "$d" ] && [ "$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" = "$d" ] &&
    c="$(git -C "$d" rev-parse --verify -q HEAD 2>/dev/null)" && s="$(git -C "$d" status --porcelain 2>/dev/null)"; then printf '%s%s' "$c" "${s:+-dirty}"
  else printf unknown; fi
}

# made_of: the kit's and the image's rows, read when a ticket starts (an update may come while it runs).
# An image of your own (TP_IMAGE) is "custom" and its ID: its name may hold an account.
made_of() {
  local id
  id="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null)" || id=""
  [[ "$id" =~ ^(sha256:)?[0-9a-f]{12,64}$ ]] || id=unknown
  printf 'kit\t%s\nimage\t%s\nimage_id\t%s\n' "$(kit_version)" "$([ -n "${TP_IMAGE:-}" ] && echo custom || echo "$IMAGE")" "$id"
}

# made_rows <run> [<made_of's rows>]: result.tsv's rows on what made the run: model and review_model (as set;
# default when not, none where no review is on), models_used and review_models_used (as the CLI named them), kit, image, image_id.
made_rows() {
  local m="default" r="none" ru="none"
  [ -z "${TP_MODEL:-}" ] || m="$(model_plain "$TP_MODEL")"
  if [ -n "${REVIEW_AGENT:-}" ] && [ "${REVIEW_ON:-on}" = on ]; then
    r="default"; [ -z "${TP_REVIEW_MODEL:-}" ] || r="$(model_plain "$TP_REVIEW_MODEL")"
    ru="$(models_used "$1" 1)"
  fi
  printf 'model\t%s\nmodels_used\t%s\nreview_model\t%s\nreview_models_used\t%s\n' "${m:-unknown}" "$(models_used "$1" 0)" "${r:-unknown}" "$ru"
  printf '%s\n' "${2:-$(made_of)}"
}

# spend_total <cost.tsv>...: one total row over the session rows of every file (a field no session
# reported stays "-"). SPEND_NEW=1: only the sessions run here (not a saved plan's).
spend_total() {
  awk -F'\t' -v new="${SPEND_NEW:-0}" '$1 != "step" && $1 != "total" && NF >= 6 && !(new && $1 ~ /^saved:/) { n++; r = 0
      for (i = 2; i <= 6; i++) if ($i ~ /^[0-9.]+$/) { s[i] += $i; has[i] = 1; r = 1 }
      k += r }
    END { printf "total"
      for (i = 2; i <= 6; i++) printf "\t%s", (i in has) ? sprintf(i < 6 ? "%.0f" : "%.6f", s[i]) : "-"
      printf "\t%d of %d\n", k, n }' "$@" 2>/dev/null
}

# spend_text <cost.tsv>...: the spend as one line of text ("" when no session ran), e.g.
#   $0.4231; tokens: 1,200 in, 3,400 out, 56,000 cache read, 7,800 cache write (2 of 2 agent sessions reported)
# Each session with no figures is said as it was: its plug-in reads none (an external agent), it was
# stopped before its CLI printed them, or its CLI printed none.
spend_text() {
  local why
  why="$(awk -F'\t' -v new="${SPEND_NEW:-0}" '$1 != "step" && $1 != "total" && NF >= 7 && !(new && $1 ~ /^saved:/) { c[$7]++ }
    END { printf "%d %d %d", c["none"], c["ended"], c["no"] }' "$@" 2>/dev/null)"
  spend_total "$@" | awk -F'\t' -v why="$why" '
    function g(v,   s) { s = sprintf("%.0f", v); while (s ~ /[0-9][0-9][0-9][0-9]/) sub(/[0-9][0-9][0-9](,|$)/, ",&", s); return s }
    function add(k, txt) { if (k > 0) parts = parts (parts == "" ? "" : ", ") k " " txt }
    { split($7, c, " of "); n = c[2] + 0; if (n == 0) exit
      split(why, m, " "); parts = ""
      add(m[1], "whose plug-in reads no spend"); add(m[2], "stopped (time limit or killed) before its CLI reported"); add(m[3], "with no figures from its CLI")
      if (c[1] + 0 == 0) {
        if (m[1] == n) print "not recorded (the agent\047s plug-in reads no spend: an external agent\047s is not seen by the kit)"
        else if (m[2] == n) print "not reported (the session was stopped, at its time limit or killed, before the agent\047s CLI printed its figures)"
        else if (m[3] == n) print "not reported (the agent\047s CLI printed no figures)"
        else print "not reported (" parts ")"
        exit }
      split("in,out,cache read,cache write", w, ","); t = ""
      for (i = 2; i <= 5; i++) if ($i != "-") t = t (t == "" ? "" : ", ") g($i) " " w[i - 1]
      printf "%s%s%s (%s agent sessions reported%s)\n", ($6 == "-" ? "dollars not reported" : sprintf("$%.4f", $6)),
        (t == "" ? "" : "; tokens: "), t, $7, (parts == "" ? "" : "; " parts) }'
}

# spend_sessions <cost.tsv>...: the session rows of the files (those that exist), each a cost.tsv row:
# a saved plan's file is in your checkout, so a row that does not read as one is left out.
# SPEND_MARK=saved: marks each step so (once).
spend_sessions() {
  local f files=()
  for f in "$@"; do [ ! -f "$f" ] || files+=("$f"); done
  [ "${#files[@]}" -gt 0 ] || return 0
  awk -F'\t' -v OFS='\t' -v mark="${SPEND_MARK:-}" 'NF == 7 && $1 != "step" && $1 != "total" && $1 ~ /^[A-Za-z0-9:._-]+$/ {
      for (i = 2; i <= 6; i++) if ($i != "-" && $i !~ /^[0-9]+(\.[0-9]+)?$/) next
      if ($7 !~ /^(yes|no|ended|none)$/) next
      if (mark != "" && index($1, mark) != 1) $1 = mark $1
      print }' "${files[@]}"
}

# spend_keep <dest> <cost.tsv>...: <dest>, a cost.tsv of the files' sessions, in order, and their total.
# <dest> may be in your checkout (a saved plan's): written as a new file that replaces whatever was
# there, never through it (> onto a link, a repo's own, writes where it points).
spend_keep() {
  local d="$1" t tot; shift
  t="$(mktemp "$d.XXXXXX")" || return 0
  { echo "$SPEND_HEAD"; spend_sessions "$@"; } > "$t" && tot="$(spend_total "$t")" &&
    printf '%s\n' "$tot" >> "$t" && chmod 644 "$t" && rm -rf "$d" && mv "$t" "$d"
  rm -f "$t"; return 0
}

# spend_seed <saved cost.tsv> <run>: a build of a saved plan: <run>/cost.tsv starts with the plan's
# sessions, marked saved:, so the ticket's spend covers its planning too.
spend_seed() { [ ! -f "$1" ] || SPEND_MARK=saved: spend_keep "$2/cost.tsv" "$1"; }

# spend_rows <cost.tsv>: result.tsv's rows: cost_usd, tokens_in, tokens_out, tokens_cache_read,
# tokens_cache_write ("not reported" where no session said) and cost_sessions ("<k> of <n>").
spend_rows() {
  spend_total "$1" | awk -F'\t' 'function v(x) { return x == "-" ? "not reported" : x }
    { printf "cost_usd\t%s\ntokens_in\t%s\ntokens_out\t%s\ntokens_cache_read\t%s\ntokens_cache_write\t%s\ncost_sessions\t%s\n",
        v($6), v($2), v($3), v($4), v($5), $7 }'
}
