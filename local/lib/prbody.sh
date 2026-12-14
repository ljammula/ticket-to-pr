#!/usr/bin/env bash
# PR bodies for run.sh: the runner writes its parts as files in a folder, and pr_body joins them,
# into the repo's pull request template when it has one. Sourced, never run.
#
# Parts (each optional): lead (warnings, first), ticket, summary, outcome, cx (complexity), closes,
# note, verify (the gate's result and what has not run).

# pr_template <work> <rev>: the repo's PR template at <rev>, as GitHub picks it: .github/, then the
# root, then docs/. Templates in a PULL_REQUEST_TEMPLATE/ folder are chosen by URL, so not here.
pr_template() {
  git -C "$1" ls-tree -r --name-only "$2" 2>/dev/null \
    | grep -iE '^(\.github/|docs/)?pull_request_template(\.md|\.txt)?$' \
    | awk '{ p = tolower($0); print (p ~ /^\.github\// ? 0 : p ~ /^docs\// ? 2 : 1) "\t" $0 }' \
    | sort | head -1 | cut -f2 || true
}

# template_at <work> <rev>: the template's text at <rev>; nothing when the repo has none.
template_at() {
  local f; f="$(pr_template "$1" "$2")"
  [ -z "$f" ] || git -C "$1" show "$2:$f"
}

# trim: drop blank lines at the start and the end.
trim() { sed -e '/./,$!d' | sed -e ':a' -e '/^\n*$/{$d;N;ba' -e '}'; }

# pr_body <parts dir> [template file]
pr_body() {
  local d="$1" t="${2:-}" p first=1
  part() { if [ -s "$d/$1" ]; then trim < "$d/$1"; fi; }
  if [ -z "$t" ] || [ ! -s "$t" ]; then
    # No template: the runner's own layout.
    for p in lead ticket summary outcome cx closes note; do
      [ -n "$(part "$p")" ] || continue
      [ "$first" = 1 ] || echo; first=0; part "$p"
    done
    [ -z "$(part verify)" ] || { echo; echo "---"; part verify; }
    return 0
  fi
  # A template: keep every line of it, and put each slot under the first heading that asks for it.
  local s="$d/.slots"; mkdir -p "$s"
  { part ticket; echo; part closes; echo; part note; } | trim > "$s/ticket"
  { part summary; echo; part cx; } | trim > "$s/summary"
  {
    if [ -n "$(part verify)" ]; then part verify; else echo "_No gate or test has run for this PR yet._"; fi
    echo; part outcome
    if grep -qE '^[[:space:]]*[-*] \[ \]' "$t"; then
      echo; echo "_ticket-to-pr ticks no box in this template: each one is for the reviewer to confirm._"
    fi
  } | trim > "$s/verify"
  [ -z "$(part lead)" ] || { part lead; echo; }
  awk -v T="$s/ticket" -v S="$s/summary" -v V="$s/verify" '
    function slurp(f,   l, out) { out = ""; while ((getline l < f) > 0) out = out l "\n"; close(f); return out }
    BEGIN { txt["t"] = slurp(T); txt["s"] = slurp(S); txt["v"] = slurp(V) }
    { sub(/\r$/, ""); print }
    /^[ \t]*(```|~~~)/ { fence = !fence; next }
    !fence && !comment && /^#+[ \t]/ {
      h = tolower($0); k = ""
      if (h ~ /type of change|checklist/) k = ""
      else if (h ~ /test|verif|validat|evidence|how (was|is) (this|it) (checked|tested)/) k = "v"
      else if (h ~ /ticket|issue|related|jira|link|reference|context/) k = "t"
      else if (h ~ /summary|description|what|changes|overview|why|motivation|purpose|solution|approach/) k = "s"
      if (k != "" && !(k in used) && txt[k] != "") { used[k] = 1; printf "\n%s\n", txt[k] }
    }
    { if (index($0, "<!--")) comment = 1; if (index($0, "-->")) comment = 0 }
    END {
      n = split("t s v", order, " ")
      for (i = 1; i <= n; i++) { k = order[i]
        if (!(k in used) && txt[k] != "") { if (!head++) printf "\n## ticket-to-pr\n"; printf "\n%s", txt[k] } }
    }' "$t"
}
