#!/usr/bin/env bash
# PR bodies for run.sh: the runner writes its parts as files in a folder, and pr_body joins them,
# into the repo's pull request template when it has one. Sourced, never run.
#
# Parts (each optional): lead (warnings, the diffs the guard named, and the runner's facts, first), ticket, summary, outcome, cx
# (complexity), closes, note, verify (what has not run, the gate's log).
#
# Text the change or the agent wrote (its summary, the gate's log, file names) goes in as text that
# cannot hide what follows it or act: no HTML comment, no @mention, no fence it can close. Its @, #N,
# :// and a / that starts a line carry a zero-width space (quiet_refs), so a workflow that greps a
# comment for "@claude" or "/deploy" at its start (or a bot that reads mentions in raw text) never
# fires on what the agent wrote.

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

# quiet_refs: stdin with "<!--" broken and a zero-width space after each @, in each #N and ://, and
# after a / that starts a line, so no mention, issue reference, link or slash command (nor a workflow's
# contains(body, '@claude') or startsWith(body, '/deploy')) reads it; it looks the same.
quiet_refs() {
  LC_ALL=C awk -v z="$(printf '\342\200\213')" '{ gsub(/<!--/, "<! --"); gsub(/@/, "@" z); o = ""
    if (match($0, /^[ \t]*\//)) $0 = substr($0, 1, RLENGTH) z substr($0, RLENGTH + 1)
    while (match($0, /#[0-9]|:\/\//)) { o = o substr($0, 1, RSTART) z; $0 = substr($0, RSTART + 1) }
    print o $0 }'
}

# inert <file> [language]: the file as a fenced block that nothing in it can close: the fence is
# longer than any run of backticks in it; through quiet_refs, for a renderer or bot that reads it anyway.
inert() {
  local n
  n="$(awk '{ s = $0; while (match(s, /`+/)) { if (RLENGTH > m) m = RLENGTH; s = substr(s, RSTART + RLENGTH) } } END { print m + 0 }' "$1")"
  [ "$n" -ge 3 ] || n=2
  local f; f="$(printf '%*s' $((n + 1)) '' | tr ' ' '`')"
  echo "${f}${2:-text}"; quiet_refs < "$1"; echo "$f"
}

# show_diffs <work> <base> <tree> <paths file>: the diffs, <base> to <tree>, of the paths listed in
# <paths file> (one a line: guard.sh's TP_GUARD_SHOW), collapsed, in a block nothing in them can
# close. Each path once, at most 20; each file's diff cut at 150 lines, each line at 300 characters,
# and 30000 characters in all, so the PR body stays within GitHub's limit. Nothing when none differs.
show_diffs() {
  local work="$1" base="$2" tree="$3" p n=0 all tmp
  [ -s "${4:-}" ] || return 0
  all="$(awk 'NF && !seen[$0]++' "$4" | wc -l | tr -d ' ')"
  tmp="$(mktemp)"
  while IFS= read -r p; do
    n=$((n + 1)); [ "$n" -le 20 ] || { echo "... $((all - 20)) more file(s) not shown"; break; }
    # No external diff or textconv: a repo's .gitattributes must not run a program here.
    git -C "$work" diff --no-ext-diff --no-textconv --no-color --no-renames "$base" "$tree" -- ":(literal)$p" 2>/dev/null \
      | awk 'NR <= 150 { print substr($0, 1, 300) } END { if (NR > 150) print "... " NR - 150 " more line(s) of this file not shown" }'
  done < <(awk 'NF && !seen[$0]++' "$4") \
    | awk 'total < 30000 { total += length($0) + 1; print; next } !cut { cut = 1; print "... the rest is not shown (30000 characters at most)" }' > "$tmp"
  if [ -s "$tmp" ]; then
    echo "<details><summary>Diffs of the files the guard asks a reviewer to read ($all)</summary>"; echo
    inert "$tmp" diff; echo "</details>"
  fi
  rm -f "$tmp"
}

# code_span <text>: one line of text as inline code (no markdown, HTML or mention inside; quiet_refs),
# the backticks around it longer than any run in it.
code_span() {
  local n f
  n="$(printf '%s\n' "$1" | awk '{ s = $0; while (match(s, /`+/)) { if (RLENGTH > m) m = RLENGTH; s = substr(s, RSTART + RLENGTH) } } END { print m + 0 }')"
  f="$(printf '%*s' $((n + 1)) '' | tr ' ' '`')"
  printf '%s %s %s' "$f" "$(printf '%s\n' "$1" | quiet_refs)" "$f"
}

# code_list [words]: names on stdin, one a line, as "`a`, `b`" (code_span each). With words, a line
# holding a space is the runner's own words (paths the runner kept have none): text, through defuse.
code_list() {
  local l n=0
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    [ "$n" = 0 ] || printf ', '; n=$((n + 1))
    case "${1:-}|$l" in words\|*' '*) printf '%s' "$l" | defuse ;; *) code_span "$l" ;; esac
  done
}

# pr_draft_note [plan]: the first lines of a PR the runner opens as a draft (TP_PR_READY=1: ready, nothing).
# Its CI should hold back what needs secrets or the open network until a person has read the change.
pr_draft_note() {
  [ "${TP_PR_READY:-0}" = 1 ] && return 0
  echo "> [!NOTE]"
  if [ "${1:-}" = plan ]; then
    echo "> Opened as a draft by ticket-to-pr: a person marks it ready for review after reading the change. A draft holds back only CI jobs that check for one (\`github.event.pull_request.draft == false\`): until then, CI that holds secrets or reaches the open network should not run its code."
  else
    echo "> Draft by ticket-to-pr. Read the change, then mark it ready. Until then, CI with secrets should not run it."
  fi
  echo
}

# pr_summary <summary> <preview>: keep both the preview and the original inside their own fences.
pr_summary() {
  if [ ! -s "$1" ]; then echo "_The agent wrote no summary._"; return; fi
  echo "The agent's summary, as it wrote it (not checked by the runner):"; echo
  if [ "$(wc -w < "$1")" -le 80 ]; then inert "$1"; return; fi
  awk '{ if (n + NF > 80) NF = 80 - n; print; n += NF; if (n == 80) exit }' "$1" > "$2"
  inert "$2"; rm -f "$2"
  echo; echo '<details><summary>Full summary</summary>'; echo
  inert "$1"; echo '</details>'
}

# defuse: lines of plain markdown (warnings that name the change's files, each line its own
# paragraph) with no HTML ("<" and "&" as entities), no @mention or #N (a zero-width space after the @ or #)
# and no link ("[" and "]" escaped). Inline code is left as it is (GitHub shows it as typed), but for
# the same zero-width space after each @ (a raw "@claude" still reads as one to a workflow): a
# backtick run opens it only where a run of the same length closes it on that line, as in CommonMark,
# and every backslash outside it is escaped, so none can turn a backtick into text or the reverse.
defuse() {
  awk -v z="$(printf '\342\200\213')" '
    function run(i,   k) { k = 0; while (substr(s, i + k, 1) == "`") k++; return k }
    function quiet(t) { gsub(/@/, "@" z, t); return t }
    { s = $0; n = length(s); o = ""; i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "`") {
          k = run(i); j = i + k; e = 0
          while (j <= n) { if (substr(s, j, 1) != "`") { j++; continue }; m = run(j); if (m == k) { e = j + k; break }; j += m }
          if (e) { o = o quiet(substr(s, i, e - i)); i = e } else { o = o substr(s, i, k); i += k }
          continue
        }
        if (c == "&") c = "&amp;"; else if (c == "<") c = "&lt;"; else if (c == "@") c = "@" z
        else if (c == "#" && substr(s, i + 1, 1) ~ /[0-9]/) c = "#" z
        else if (c == "[" || c == "]" || c == "\\") c = "\\" c
        o = o c; i++
      }
      print o }'
}

# unasked <repo> <base> <tree> <ticket file>: added code the ticket does not name (unasked.py: no
# model, runs nothing of the change), as markdown. It never stops a run, but a check that did not
# finish says so: silence would read as nothing found.
unasked() {
  local out
  if out="$(python3 -I -B "${BASH_SOURCE[0]%/*}/unasked.py" "$@" 2>/dev/null)" && [ -n "$out" ]; then printf '%s\n' "$out" | defuse
  else echo "**Not in the ticket?** The check for code the ticket does not name did not finish: read the diff for it."; fi
}

# pr_guard_warnings <file>: save the original count for best of N. Group only
# the two single-path forms, at their first occurrence. The guard fences a
# name with more backticks than any run inside it.
pr_guard_warnings() {
  awk 'NF' > "$1" || return 1
  LC_ALL=C awk '
    BEGIN { expected = "expected output changed: " }
    {
      prefix = index($0, expected) == 1 ? expected : ""
      text = substr($0, length(prefix) + 1)
      if (match(text, /^`+ /)) {
        fence = substr(text, 1, RLENGTH - 1)
        end = index(text, " " fence)
        tail = substr(text, end + length(fence) + 1)
        if (end && (prefix ? (tail == "" || tail == " (deleted)") : tail ~ /^: /)) {
          key = prefix tail
          if (!(key in first)) { first[key] = ++n; before[n] = prefix; after[n] = tail }
          i = first[key]
          names[i] = names[i] (names[i] ? ", " : "") substr(text, 1, end + length(fence))
          next
        }
      }
      names[++n] = $0
    }
    END { for (i = 1; i <= n; i++) print before[i] names[i] after[i] }' "$1"
}

# safe_hosts: host names, one a line, as "`a`, `b`": names only (the box chose them), the first 8,
# then how many more; anything else is counted, not shown.
safe_hosts() {
  awk '!seen[$0]++' | awk '
    /^[A-Za-z0-9][A-Za-z0-9._:-]*$/ && length($0) <= 100 { if (n < 8) out = out (n ? ", " : "") "`" $0 "`"; n++; next }
    NF { odd++ }
    END { if (n > 8) out = out ", " (n - 8) " more"; if (odd) out = out (out != "" ? ", " : "") odd " odd name(s)"; printf "%s", out }'
}

# net_hosts <egress summary>: "reached `a`, `b`; refused `c`" from egress_summary's lines, and
# "; your upstream proxy refused `d`" for hosts the list allowed and the dev's own proxy did not.
net_hosts() {
  local ok no up
  ok="$(sed -n 's/^allowed \([^ ]*\): .*/\1/p' "$1" 2>/dev/null | safe_hosts)"
  no="$(grep -v ' (upstream refused): ' "$1" 2>/dev/null | sed -n 's/^refused \([^ ]*\) .*/\1/p' | safe_hosts)"
  up="$(sed -n 's/^refused \([^ ]*\) (upstream refused): .*/\1/p' "$1" 2>/dev/null | safe_hosts)"
  printf 'reached %s; refused %s%s' "${ok:-none}" "${no:-none}" "${up:+; your upstream proxy refused $up}"
}

# gate_notes <gate log>: each "TP-NOTE: " line the stack gate printed (a check it skipped or
# downgraded), for the warning block. The change's tests write to the same log, so each is shown as
# inline code, at most 10, each cut at 300 characters.
gate_notes() {
  local l
  grep '^TP-NOTE: ' "$1" 2>/dev/null | cut -c10-309 | tr -d '\r' | awk '!seen[$0]++ && ++n <= 10' \
    | while IFS= read -r l; do echo "Gate note: $(code_span "$l")"; done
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
  # A template: keep every line of it but its comments (hints for a person), and put each slot under
  # the first heading that asks for it.
  local s="$d/.slots"; mkdir -p "$s"
  { part ticket; echo; part closes; echo; part note; } | trim > "$s/ticket"
  { part summary; echo; part cx; } | trim > "$s/summary"
  {
    if [ -n "$(part verify)" ]; then part verify; else echo "_No gate or test has run for this PR yet._"; fi
    echo; part outcome
  } | trim > "$s/verify"
  [ -z "$(part lead)" ] || { part lead; echo; }
  awk -v T="$s/ticket" -v S="$s/summary" -v V="$s/verify" '
    function slurp(f,   l, out) { out = ""; while ((getline l < f) > 0) out = out l "\n"; close(f); return out }
    BEGIN { txt["t"] = slurp(T); txt["s"] = slurp(S); txt["v"] = slurp(V) }
    { sub(/\r$/, "") }
    !fence && !comment && /^[ \t]*<!--/ { comment = 1 }
    comment {
      if (!index($0, "-->")) next
      comment = 0; $0 = substr($0, index($0, "-->") + 3)
      if ($0 !~ /[^ \t]/) next
    }
    { print }
    /^[ \t]*(```|~~~)/ { fence = !fence; next }
    !fence && /^#+[ \t]/ {
      h = tolower($0); k = ""
      if (h ~ /type of change|checklist/) k = ""
      else if (h ~ /test|verif|validat|evidence|how (was|is) (this|it) (checked|tested)/) k = "v"
      else if (h ~ /ticket|issue|related|jira|link|reference|context/) k = "t"
      else if (h ~ /summary|description|what|changes|overview|why|motivation|purpose|solution|approach/) k = "s"
      if (k != "" && !(k in used) && txt[k] != "") { used[k] = 1; printf "\n%s\n", txt[k] }
    }
    END {
      n = split("t s v", order, " ")
      for (i = 1; i <= n; i++) { k = order[i]
        if (!(k in used) && txt[k] != "") { if (!head++) printf "\n## ticket-to-pr\n"; printf "\n%s", txt[k] } }
    }' "$t"
}
