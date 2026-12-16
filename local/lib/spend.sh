#!/usr/bin/env bash
# Model spend: what each agent session cost, as the agent's CLI reports it (the plug-in's optional
# agent_usage, local/agents/README.md), kept in <run>/cost.tsv. Tracked, never a limit. The figures
# come from what the box printed, so only plain numbers are kept; anything else reads as "-", and a
# session whose CLI reported nothing as not reported. Sourced by run.sh and eval/score.sh.
#
# cost.tsv: step input output cache_read cache_write usd reported, one row per agent session
# (plan, plan-revise, agent-1, agent-2) and a last row, total, whose reported is "<k> of <n>".
#   input: tokens not read from or written to the prompt cache; usd: dollars, where the CLI says.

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

# spend_step <run> <step> [<home>]: add the session's row to <run>/cost.tsv (its log is
# <run>/<step>.log) and write the total again. Never fails: a parse error is "not reported".
spend_step() {
  local f="$1/cost.tsv" u="" row
  if declare -F agent_usage >/dev/null; then u="$(agent_usage "$1/$2.log" "${3:-}" 2>/dev/null | head -1)" || u=""; fi
  row="$(printf '%s\n' "$u" | spend_clean)" || row=$'-\t-\t-\t-\t-'
  case "$row" in *[0-9]*) row="$row	yes" ;; *) row="$row	no" ;; esac
  { [ -s "$f" ] && grep -v '^total	' "$f" || echo "$SPEND_HEAD"; printf '%s\t%s\n' "$2" "$row"; } > "$f.n" 2>/dev/null &&
    { cat "$f.n"; spend_total "$f.n"; } > "$f" 2>/dev/null
  rm -f "$f.n"; return 0
}

# spend_total <cost.tsv>...: one total row over the session rows of every file (a field no session
# reported stays "-").
spend_total() {
  awk -F'\t' '$1 != "step" && $1 != "total" && NF >= 6 { n++; r = 0
      for (i = 2; i <= 6; i++) if ($i ~ /^[0-9.]+$/) { s[i] += $i; has[i] = 1; r = 1 }
      k += r }
    END { printf "total"
      for (i = 2; i <= 6; i++) printf "\t%s", (i in has) ? sprintf(i < 6 ? "%.0f" : "%.6f", s[i]) : "-"
      printf "\t%d of %d\n", k, n }' "$@" 2>/dev/null
}

# spend_text <cost.tsv>...: the spend as one line of text ("" when no session ran), e.g.
#   $0.4231; tokens: 1,200 in, 3,400 out, 56,000 cache read, 7,800 cache write (2 of 2 agent sessions reported)
spend_text() {
  spend_total "$@" | awk -F'\t' '
    function g(v,   s) { s = sprintf("%.0f", v); while (s ~ /[0-9][0-9][0-9][0-9]/) sub(/[0-9][0-9][0-9](,|$)/, ",&", s); return s }
    { split($7, c, " of "); if (c[2] + 0 == 0) exit
      if (c[1] + 0 == 0) { print "not reported (the agent\047s CLI gives no figures here)"; exit }
      split("in,out,cache read,cache write", w, ","); t = ""
      for (i = 2; i <= 5; i++) if ($i != "-") t = t (t == "" ? "" : ", ") g($i) " " w[i - 1]
      printf "%s%s%s (%s agent sessions reported)\n", ($6 == "-" ? "dollars not reported" : sprintf("$%.4f", $6)),
        (t == "" ? "" : "; tokens: "), t, $7 }'
}

# spend_rows <cost.tsv>: result.tsv's rows: cost_usd, tokens_in, tokens_out, tokens_cache_read,
# tokens_cache_write ("not reported" where no session said) and cost_sessions ("<k> of <n>").
spend_rows() {
  spend_total "$1" | awk -F'\t' 'function v(x) { return x == "-" ? "not reported" : x }
    { printf "cost_usd\t%s\ntokens_in\t%s\ntokens_out\t%s\ntokens_cache_read\t%s\ntokens_cache_write\t%s\ncost_sessions\t%s\n",
        v($6), v($2), v($3), v($4), v($5), $7 }'
}
