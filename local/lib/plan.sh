#!/usr/bin/env bash
# The planning phase: before code, an agent writes a plan with HumanLayer's rpi skill (vendored in
# local/vendor/rpi). Every ticket gets one unless it says "plan: skip" (with no plan: line, TP_PLAN
# decides: skip for easy tickets, review for medium and hard by default), and every plan waits in the
# repo's .ticket-to-pr/plans/<ticket id>/ (uncommitted, gitignored) for the person at this Mac:
# run.sh --approve builds it. With --plan-pr it waits in a draft PR until someone adds the
# plan-approved label. A ticket that says "plan: auto" is built straight away, unless its plan
# touches a path listed in the repo's .ticket-to-pr/plan-paths.
# The agent reads and writes the plan in .agents/artifacts/<id> (plan_dir); the runner moves it
# to .ticket-to-pr/plans/<id> (PLANS) in your checkout and in a plan PR, so agents never write
# there (.ticket-to-pr/ is protected). A dot folder: pytest, go test, jest and vitest skip it by
# default, but a pytest whose norecursedirs drops the ".*" default collects it; so every saved plan's
# doctest prompts (>>> and ...) carry a zero-width space (plan_defuse), and pytest --doctest-glob='*.md'
# finds no example to run there. A build never commits a plan: it stays in .ticket-to-pr/plans/<id>/,
# gitignored, with built.md saying where the code went.
# Sourced by run.sh, never run.

# repo_shaped and repo_names (plain_tree's check) are guard.sh's, term_text box.sh's: run.sh has sourced both.
# shellcheck source=local/lib/guard.sh
declare -F repo_shaped >/dev/null || . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/guard.sh"
# shellcheck source=local/lib/box.sh
declare -F term_text >/dev/null || . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/box.sh"   # term_text

PLAN_LABEL=plan-approved
PLAN_MARK='<!-- ticket-to-pr'   # starts the runner's own comments, so they are never read as feedback

plan_dir() { printf '.agents/artifacts/%s' "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; }  # plan_dir <tid>

# plan_mode <ticket>: review (wait for a person), auto (wait only when the plan touches a risky path)
# or skip (no plan). The ticket's plan: line, else TP_PLAN for the ticket's size (config_value: your
# shell, the repo's .ticket-to-pr/config, yours; by default skip for easy, review for medium and hard). "false" and "no" mean skip; any
# other word is review.
plan_mode() {
  local v z; v="$(plan_field "$1")"
  if [ -z "$v" ]; then
    z="$(ticket_size "$1" 2>/dev/null)" || z=medium
    v="$(config_value TP_PLAN "$z")"; v="$(printf '%s' "${v%%$'\t'*}" | tr '[:upper:]' '[:lower:]')"
  fi
  case "$v" in skip|false|no) echo skip ;; auto) echo auto ;; *) echo review ;; esac
}
# plan_field <ticket>: its plan: line's word, lower case, without a comment; empty when it has none.
plan_field() { field plan "$1" | sed 's/[[:space:]]*#.*//' | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'; }
# plan_from <ticket> <size>: where plan_mode's answer came from, as config_size says a setting's source.
plan_from() {
  local v
  if [ -n "$(plan_field "$1")" ]; then echo "from the ticket"; else v="$(config_value TP_PLAN "$2")"; echo "${v#*$'\t'}"; fi
}

# risky_files <patterns file>: the paths on stdin that match a pattern (one shell glob per line,
# where * also matches /; blank lines and # comments ignored).
risky_files() {
  local f g
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    while IFS= read -r g; do
      case "$g" in ''|'#'*) continue ;; esac
      # shellcheck disable=SC2053  # $g is a glob on purpose
      if [[ $f == $g ]]; then printf '%s\n' "$f"; break; fi
    done < "$1"
  done
}

PLANS=.ticket-to-pr/plans   # where plans live in a repo: one folder per ticket id
OLD_PLANS=backlog/plans     # where they lived before: one waiting there moves (plan_move)
PLAN_LIST=plan-files.md     # in a plan PR's folder: the plan's file list (plan_list), checked before its build

# plan_path_ok <top> <rel>...: each <rel> under <top> holds no link, in any of its folders that exist,
# and stays inside <top>. A repo can commit .ticket-to-pr/plans (or .ticket-to-pr, backlog/plans) as a
# link, and the runner writes, moves and rm -rf's there: through a link, outside the repo (~/Documents).
plan_path_ok() {
  local top rel rest c p real
  [ -e "$1" ] || return 0   # none yet: mkdir -p makes plain folders
  top="$(cd "$1" 2>/dev/null && pwd -P)" || { say "$1 is not a folder"; return 1; }
  shift
  for rel in "$@"; do
    rest="$rel"; p="$top"
    while [ -n "$rest" ]; do
      c="${rest%%/*}"; if [ "$c" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
      p="$p/$c"
      [ ! -L "$p" ] || { say "${p#"$top"/} in $top is a link: the runner writes and deletes under $rel, so it would reach outside the repo. Remove the link (git rm, if it is committed) and run again"; return 1; }
      [ -d "$p" ] || break
    done
    [ -d "$p" ] || p="$(dirname "$p")"
    real="$(cd "$p" 2>/dev/null && pwd -P)" || real=""
    case "$real" in "$top"|"$top"/*) ;; *) say "$rel in $top leads outside it: the run stops"; return 1 ;; esac
  done
}

# plan_plain <top> <rel>: what the runner keeps in your checkout's <rel> (a saved plan folder) is its
# own: no entry in it is a link or anything but a plain file or folder (the runner writes cost.tsv and
# more there), and none is tracked by git (a committed plan folder is the repo's, not the runner's).
plan_plain() {
  local d="$1/$2" odd
  [ -e "$d" ] || [ -L "$d" ] || return 0
  odd="$(find "$d" ! -type f ! -type d -print 2>/dev/null | head -1)"
  [ -z "$odd" ] || { say "$2 in $1 holds a link or special file ($(printf '%s\n' "${odd#"$d"/}" | term_text)): the runner writes there, so it would write through it. Remove it and run again"; return 1; }
  [ -z "$(git -C "$1" ls-files -- "$2" 2>/dev/null | head -1)" ] \
    || { say "$2 in $1 is committed to the repo: the runner keeps its own (uncommitted) plans there. Check out your default branch, or git rm -r --cached it, and run again"; return 1; }
}

# plan_dest_ok <dest>: plan_path_ok and plan_plain for a plan's folder in a checkout, <top>/.ticket-to-pr/plans/<tid>.
plan_dest_ok() {
  local top="${1%/"$PLANS"/*}"
  [ "$top" != "$1" ] || top="$(dirname "$1")"
  plan_path_ok "$top" "${1#"$top"/}" && plan_plain "$top" "${1#"$top"/}"
}

# plan_put <src> <dest>: <src> (a file the runner made in <dest>'s folder) becomes <dest>. Whatever was
# at <dest> goes first: > or cp onto a link writes where it points, and mv onto a link to a folder moves into it.
plan_put() { rm -rf "$2" && mv "$1" "$2"; }

# plan_ignored <repo>: a repo onboarded before plans moved to .ticket-to-pr/plans/ may not ignore it,
# and a waiting plan would show in git status (and could be committed): add it to the repo's own
# .git/info/exclude (never a tracked file) when no ignore rule covers it.
plan_ignored() {
  local ex
  ! git -C "$1" check-ignore -q --no-index -- "$PLANS/x/plan.md" 2>/dev/null || return 0
  ex="$(git -C "$1" rev-parse --git-path info/exclude 2>/dev/null)" || return 0
  case "$ex" in /*) ;; *) ex="$1/$ex" ;; esac
  mkdir -p "$(dirname "$ex")" && printf '/%s/\n' "$PLANS" >> "$ex" &&
    say "added /$PLANS/ to $ex: no ignore rule of this repo covered the plans waiting there"
}

# plan_defuse <folder>: every ">>>" in the plan's markdown, and a "..." that starts a line, gets a
# zero-width space before its last character: it reads the same, but no doctest prompt is left to run
# (Python reads a lone carriage return as a line break, so ">>>" is broken wherever it stands).
plan_defuse() {
  local f t
  [ -d "$1" ] || return 0
  find "$1" -type f -iname '*.md' | while IFS= read -r f; do
    LC_ALL=C grep -qE '>>>|^[[:space:]]*\.\.\.' "$f" || continue
    t="$(mktemp "$f.XXXXXX")" || continue
    LC_ALL=C awk -v z="$(printf '\342\200\213')" '{ gsub(/>>>/, ">>" z ">") }
      match($0, /^[ \t]*\.\.\./) { $0 = substr($0, 1, RLENGTH - 1) z substr($0, RLENGTH) } 1' "$f" > "$t" && chmod 644 "$t" && plan_put "$t" "$f"
  done
}

# plan_waiting <repo> <tid> [<dir>]: a plan is waiting for review in the checkout (there, a markdown
# file in it, not committed, not built). A folder holding only cost.tsv is a plan PR's spend.
plan_waiting() {
  local d="${3:-$PLANS}/$2"
  [ -d "$1/$d" ] && [ ! -f "$1/$d/built.md" ] && [ -n "$(find "$1/$d" -name '*.md' 2>/dev/null | head -1)" ] &&
    [ -z "$(git -C "$1" ls-files -- "$d" 2>/dev/null)" ]
}

# plan_move <repo> <tid>: a plan waiting in the old backlog/plans/<tid> moves to .ticket-to-pr/plans/<tid>,
# where a test runner never collects it.
plan_move() {
  # Only when there is one: a repo's own backlog/ may be a link, and that is no reason to stop.
  [ -e "$1/$OLD_PLANS/$2" ] || [ -L "$1/$OLD_PLANS/$2" ] || return 0
  { plan_path_ok "$1" "$PLANS/$2" "$OLD_PLANS/$2" && plan_plain "$1" "$OLD_PLANS/$2"; } \
    || { say "the plan in $OLD_PLANS/$2 was not moved (see above)"; return 1; }
  if plan_waiting "$1" "$2" "$OLD_PLANS" && ! plan_waiting "$1" "$2"; then
    mkdir -p "$1/$PLANS" && rm -rf "${1:?}/$PLANS/$2" && mv "$1/$OLD_PLANS/$2" "$1/$PLANS/$2" &&
      plan_defuse "$1/$PLANS/$2" && say "moved the plan waiting in $OLD_PLANS/$2 to $PLANS/$2 (a test runner that reads markdown skips it there)"
    rmdir "$1/$OLD_PLANS" 2>/dev/null || true
  fi
}

# plan_files <list> <out>: the agent's list of the files its plan touches (.ticket-plan-files), keeping
# only lines that are plain repository paths (letters, digits, . _ / + @ -; no leading - or /, no ..),
# at most 300 characters, into <out>; prints how many other lines it dropped. Its names reach your
# terminal and the plan PR, where an escape sequence or "<!--" could act. A path is written as git
# names it (./scripts/check.sh as scripts/check.sh), so the protected and risky patterns match it.
plan_files() {
  : > "$2"
  LC_ALL=C awk -v out="$2" '{ sub(/\r$/, ""); gsub(/\/\/+/, "/"); while (sub(/\/\.\//, "/")) ; while (sub(/^\.\//, "")) ; } !NF { next }
    /^[A-Za-z0-9._+@][A-Za-z0-9._\/+@-]*$/ && length($0) <= 300 && $0 !~ /(^|\/)\.\.(\/|$)/ { print > out; next }
    { odd++ } END { close(out); print odd + 0 }' "$1"
}

# plan_protected <files list>: the files in the plan's list that the guard refuses outright (guard.sh's
# PROTECTED and GIT_META), from its plain paths only (plan_files: the names reach your terminal), in
# any letter case (on macOS .GITHUB/x is .github/x).
plan_protected() {
  local ok
  [ -s "$1" ] || return 0
  # A failure is named like a protected file: the callers stop on any name, an empty answer would pass.
  ok="$(mktemp)" || { echo "(the runner could not write a temp file to check the plan's names)"; return 0; }
  { plan_files "$1" "$ok" >/dev/null && fold_match "$PROTECTED|$GIT_META" < "$ok"; } || echo "(the runner could not check the plan's names)"
  rm -f "$ok"
}

# plan_list_clean <list> <out>: the list's plain paths (plan_files) into <out>, ending in a line that says how many
# others were left out. That line is no path: whoever reads the list again counts it, so a list that lost a
# line never passes for a whole one (plan_outside).
plan_list_clean() {
  local odd; odd="$(plan_files "$1" "$2")" || return 1
  [ "$odd" = 0 ] || echo "($odd line(s) left out: not plain repository paths)" >> "$2"
}

# plan_approved <run> <list> <feedback>: a person approved this plan: its file list, and whether the build
# reads feedback written after that list, kept in the run folder for plan_outside. Before any agent runs.
plan_approved() {
  : > "$1/approved-files"; [ ! -f "$2" ] || [ -L "$2" ] || cp "$2" "$1/approved-files"
  [ ! -s "$3" ] || : > "$1/approved-feedback"
}

LOCKFILE='(^|/)(go\.(sum|work\.sum)|package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|uv\.lock|poetry\.lock|pdm\.lock|Pipfile\.lock|Cargo\.lock|Gemfile\.lock|composer\.lock)$'
# plan_outside <run> <work> <base> <the ticket's own path>: one line for the PR that names the files the change
# touches and the approved plan did not list; nothing when no person approved a plan. Only a pointer for the
# reader: it stops nothing. Tests and lockfiles are left out (the guard names what matters in them). A
# renamed file counts as both its paths; a listed folder covers what is in it.
plan_outside() {
  local run="$1" odd names n late="" TP_AVA
  [ -f "$run/approved-files" ] || return 0
  odd="$(plan_files "$run/approved-files" "$run/approved-files.ok")" || odd=1
  if [ "$odd" != 0 ] || [ ! -s "$run/approved-files.ok" ]; then
    echo "The change was not compared with the approved plan: its file list is empty or had lines that are not plain paths."; return 0
  fi
  TP_AVA="$(ava_repo "$2" "$3")"
  git -C "$2" -c core.quotePath=false diff --no-renames --name-only "$3" HEAD \
    | awk -v self="$4" 'NR == FNR { sub(/\/$/, ""); ok[$0] = 1; next }
        $0 == self { next }
        { p = $0; while (!(p in ok) && sub(/\/[^\/]*$/, "", p)) ; if (!(p in ok)) print }' "$run/approved-files.ok" - \
    | grep -vE "$LOCKFILE" | while IFS= read -r n; do is_test_file "$n" || printf '%s\n' "$n"; done > "$run/outside-plan" || true
  n="$(wc -l < "$run/outside-plan" | tr -d ' ')"
  [ "$n" != 0 ] || return 0
  [ ! -e "$run/approved-feedback" ] || late=" The plan's list is older than the feedback this build also read, which may have asked for them."
  names="$(head -10 "$run/outside-plan" | while IFS= read -r f; do printf ', %s' "$(code_span "$f")"; done)"
  echo "Not in the approved plan's file list: ${names#, }$([ "$n" -le 10 ] || echo " and $((n - 10)) more").$late"
}

# plan_list <list> <plan folder>: the list's plain paths (plan_files) into the folder as PLAN_LIST,
# which a plan PR carries; no list leaves the folder's own.
plan_list() {
  [ -s "$1" ] || return 0
  rm -f "$2/$PLAN_LIST"; plan_list_clean "$1" "$2/$PLAN_LIST"
}

# plan_protected_stop <tid> <protected files> <dir>: the not-done outcome's text when a plan needs a person.
plan_protected_stop() {
  printf '%s: the plan changes protected paths (%s): a person makes this change; the plan is in %s' \
    "$1" "$(printf '%s\n' "$2" | paste -sd, - | sed 's/,/, /g')" "$3"
}

# plain_tree <work> <plan dir>: the agent wrote the plan folder, so before the host copies, reads or
# writes into it: only plain files and folders stay (a link could aim a later copy or cat at
# ~/.ssh), no .git in any case (a planted repo or gitfile copied into your checkout would run its
# hooks or fsmonitor there on your next git command), and the folder must really be inside <work>.
# Fails when it is not, or when a folder in it (the plan folder too) is one git may take for a
# repository (repo_shaped: HEAD with refs, objects or commondir), which a plan never needs (it is removed).
# Then plan_md_only keeps only markdown.
plain_tree() {
  local d="$1/$2" real top bad
  [ -e "$d" ] || [ -L "$d" ] || return 0
  real="$(cd "$d" 2>/dev/null && pwd -P)" && top="$(cd "$1" && pwd -P)" || real=""
  # Exactly <work>/<plan dir>: a link on the way (the folder or one above it) could lead elsewhere,
  # even inside the work tree, where the removals below would act on the repo's own files.
  [ -n "$real" ] && [ "$real" = "$top/${2%/}" ] || { say "the plan folder $2 leads outside the work tree"; return 1; }
  # Pre-order (\;): a folder the agent locked (chmod 000) is opened before find goes into it.
  find "$d" -type d -exec chmod 755 {} \;
  find "$d" ! -type f ! -type d -exec rm -f {} +
  find "$d" -mindepth 1 -iname .git -prune -exec rm -rf {} +
  # A name with a newline would split into other names in every list below (repo_shaped's too).
  LC_ALL=C find "$d" -mindepth 1 -name "$(printf '*[\001-\037\177]*')" -prune -exec rm -rf {} +
  [ -z "$(find "$d" -mindepth 1 \( -iname .git -o ! -type f ! -type d \) -print | head -1)" ] \
    || { say "the plan folder $2 still holds a link or a .git"; return 1; }
  bad="$(repo_names "$1" "$2" | repo_shaped)"
  if [ -n "$bad" ]; then
    printf '%s\n' "$bad" | while IFS= read -r real; do [ -z "$real" ] || rm -rf "${1:?}/$real"; done
    say "the plan folder $2 held a folder git takes for a repository (HEAD with refs, objects or commondir): $(printf '%s\n' "$bad" | head -1 | term_text)"; return 1
  fi
  plan_md_only "$d" "$2"
}

# plan_md_only <folder> <name>: a plan is markdown, and it lands in your checkout (and a plan PR),
# where your own go test ./..., pytest or jest would run a notes_test.go, conftest.py or x.test.js
# the agent put there. So only plain *.md files stay (any case), never a dotfile or dot-folder, nor an
# agent's instruction file (CLAUDE.md, AGENTS.md, GEMINI.md, and *.local.md and *.override.md such
# as CLAUDE.local.md and AGENTS.override.md: your own agent would obey one there), none executable. What goes is named on the terminal and in $PLAN_DROPPED (run.sh: the run folder).
plan_md_only() {
  local gone folded f
  # agents.md also by its folded name (agent(long s).md): a Mac's disk reads that as the file.
  folded="$(cd "$1" && LC_ALL=C find . -mindepth 1 -type f -iname "*$(printf '\305\277')*.md" -print0 | while IFS= LC_ALL=C read -r -d '' f; do
    [ "$(printf '%s\n' "${f##*/}" | fold_name)" = agents.md ] && rm -f "$f" && printf '%s\n' "$f"; done | cut -c3- | term_text)"
  gone="$(cd "$1" && find . -mindepth 1 \( -name '.*' -o ! -type d \( ! -iname '*.md' -o -iname claude.md \
    -o -iname agents.md -o -iname agent.md -o -iname gemini.md -o -iname '*.local.md' -o -iname '*.override.md' \) \) -prune -print -exec rm -rf {} + | cut -c3- | term_text)"
  gone="$(printf '%s\n%s' "$folded" "$gone" | sed '/^$/d')"
  find "$1" -type f -exec chmod 644 {} +
  plan_defuse "$1"
  [ -n "$gone" ] || return 0
  say "the plan folder $2 held files that are not plain markdown, removed (your tests could run them): $(printf '%s\n' "$gone" | head -10 | paste -sd, - | sed 's/,/, /g')"
  [ -z "${PLAN_DROPPED:-}" ] || printf '%s\n' "$gone" >> "$PLAN_DROPPED"
}

# save_plan <work> <plan dir> <run> <dest>: the agent's plan, into the checkout, with what planning
# has cost so far (plan_cost) and its file list (plan-files, its plain paths only), which --approve
# checks for protected paths (plan_protected).
save_plan() {
  local keep
  plan_dest_ok "$4" || return 1
  plain_tree "$1" "$2" || return 1
  keep="$(mktemp -d)"; plan_cost "$4" "$3" "$keep/cost.tsv"
  rm -rf "$4"; mkdir -p "$(dirname "$4")"; cp -R "$1/$2" "$4"
  if [ -s "$3/plan-summary.md" ]; then cp "$3/plan-summary.md" "$keep/summary.md" && plan_put "$keep/summary.md" "$4/summary.md"; fi
  if [ -s "$3/plan-files" ]; then plan_list_clean "$3/plan-files" "$keep/plan-files" && plan_put "$keep/plan-files" "$4/plan-files"; fi
  [ ! -f "$keep/cost.tsv" ] || plan_put "$keep/cost.tsv" "$4/cost.tsv"; rm -rf "$keep"
}

# plan_cost <saved> <run> [<out>]: the planning sessions' spend (local/lib/spend.sh): <saved>/cost.tsv's
# sessions (an earlier plan or revision, unless that plan was built) and then <run>'s, into <out>
# (default <saved>/cost.tsv). A build of the plan starts its own cost.tsv from it (spend_seed).
plan_cost() {
  local out="${3:-$1/cost.tsv}" old=()
  # The earlier spend is read from a copy outside the plan folder, and a link is never read.
  [ -f "$1/built.md" ] || [ ! -f "$1/cost.tsv" ] || [ -L "$1/cost.tsv" ] || { old=("$(mktemp)"); cp "$1/cost.tsv" "${old[0]}"; }
  mkdir -p "$(dirname "$out")"
  [ -z "$(spend_sessions ${old[@]+"${old[@]}"} "$2/cost.tsv")" ] || spend_keep "$out" ${old[@]+"${old[@]}"} "$2/cost.tsv"
  rm -f ${old[@]+"${old[@]}"}
}

# plan_ledger <run> <saved>: after each build session of a saved plan, the ticket's spend so far (the
# plan's, earlier attempts' and this run's) goes back to <saved>/cost.tsv, so a rerun after NOT DONE
# starts from all of it (spend_seed), not from the plan's alone.
plan_ledger() {
  local t
  [ -f "$1/cost.tsv" ] || return 0
  mkdir -p "$2" && t="$(mktemp "$2/cost.tsv.XXXXXX")" && cp "$1/cost.tsv" "$t" && chmod 644 "$t" && plan_put "$t" "$2/cost.tsv"
}

# plan_out <work> <tid> <plan dir>: move the agent's plan to .ticket-to-pr/plans/<tid> and stage it there.
plan_out() {
  plan_path_ok "$1" "$PLANS/$2" "$3" || return 1
  plain_tree "$1" "$3" || return 1
  [ -d "$1/$3" ] || return 0
  git -C "$1" rm -rq --cached --ignore-unmatch -- "$3" >/dev/null
  rm -rf "${1:?}/$PLANS/$2"; mkdir -p "$1/$PLANS"; mv "$1/$3" "$1/$PLANS/$2"
  git -C "$1" add -f -- "$PLANS/$2"   # -f: the plans folder is gitignored for waiting plans
}

# plan_keep <work> <tid> <plan dir>: keep the plan out of the build's commit (a plan PR's copy
# comes off its branch too).
plan_keep() { git -C "$1" rm -rq --cached --ignore-unmatch -- "$3" "$PLANS/$2" >/dev/null; }

# plan_built <work> <plan dir> <dest> <where> [<cost.tsv>]: the plan as built, into the checkout's
# .ticket-to-pr/plans/<id> (gitignored), keeping your feedback and the summary, with built.md naming
# where the code went, so the plan no longer counts as waiting; cost.tsv: the ticket's spend.
plan_built() {
  local tmp f
  plan_dest_ok "$3" || { say "the built plan was not saved in $3"; return 0; }
  tmp="$(mktemp -d)"
  # A plan folder plain_tree refuses (it leads out of the work tree, or holds a repository) is not
  # kept, but the checkout still records where the code went, so the plan no longer waits.
  if plain_tree "$1" "$2"; then
    if [ -d "$1/$2" ]; then cp -R "$1/$2" "$tmp/plan"; else mkdir "$tmp/plan"; fi
  else say "the plan folder $2 was not kept (above); $3 records the build only"; mkdir "$tmp/plan"; fi
  for f in "$3"/feedback*.md "$3/summary.md" "${5:-}"; do
    [ ! -f "$f" ] || [ -L "$f" ] || { rm -rf "$tmp/plan/${f##*/}"; cp "$f" "$tmp/plan/"; }
  done
  rm -rf "$tmp/plan/built.md"; printf 'Built: %s\n' "$4" > "$tmp/plan/built.md"
  rm -rf "$3"; mkdir -p "$(dirname "$3")"; mv "$tmp/plan" "$3"; rmdir "$tmp"
}

plan_note() {  # plan_note <plan pr> <reviewed>: the build PR's line about its plan
  if [ -n "$1" ]; then echo "Plan: reviewed in this PR, in its earlier commits; the build took it off the branch."
  elif [ "$2" = 1 ]; then echo "Plan: reviewed and approved before the build; on the author's machine, not committed."
  else echo "Plan: not reviewed (no risky path); on the author's machine, not committed."; fi
}

# plan_in <work> <tid> <plan dir>: a plan PR's plan back where the agent reads it.
plan_in() {
  plan_path_ok "$1" "$PLANS/$2" "$3" || return 1
  [ -d "$1/$PLANS/$2" ] || return 0
  mkdir -p "$(dirname "$1/$3")"; rm -rf "${1:?}/$3"; mv "$1/$PLANS/$2" "$1/$3"
}

PLAN_REVIEW=REVIEW.md   # in a waiting plan's folder: its next steps (plan_review); no agent or PR sees it

# plan_review <me> <t> <tid> <list>: a waiting plan's next steps and its file list, for its REVIEW.md.
plan_review() {
  cat <<EOF
# $3: plan waiting for review

1. Edit the plan files in this folder.
2. Build it (opens a draft PR with the code):

    $1 --approve $2

Other options:

| Want | Run |
|---|---|
| Build with notes | add feedback.md here, then \`$1 --approve $2\` |
| Agent rewrites the plan | add feedback.md here, then \`$1 $2\` |
| Coworker review | \`$1 --plan-pr $2\` |

Files this plan will touch (\`plan-files\`). The PR names any other file the build changes, so edit
\`plan-files\` too if your edit changes which files it touches:

$(if [ -s "$4" ]; then sed 's/^/    /' "$4"; else echo "    (the plan lists none, so the build cannot be compared with it)"; fi)

Written by the runner. Agents and PRs never see this file.
EOF
}

# plan_next <saved> <repo> <ticket> <tid>: what the person can do with a waiting plan, on the terminal
# and in the plan folder's REVIEW.md (plan_review). From the repo, with the command on PATH, as
# `ticket-to-pr ... <tid>`; elsewhere as the full run.sh command.
plan_next() {
  local dir="$1/" me="$HERE/run.sh" t="$2 $3" top f
  top="$(git rev-parse --show-toplevel 2>/dev/null)" && top="$(cd "$top" && pwd -P)"
  if [ "$top" = "$2" ] && command -v ticket-to-pr >/dev/null; then
    dir="${1#"$2"/}/"; me="ticket-to-pr"
    t="$3"; [ "$(find_ticket "$2" "$4" 2>/dev/null)" != "$3" ] || t="$4"
  fi
  # A fresh file renamed into place: a link planted at REVIEW.md is replaced, never followed.
  if [ -d "$1" ] && [ ! -L "$1" ] && f="$(mktemp "$1/.review.XXXXXX")"; then
    plan_review "$me" "$t" "$4" "$1/plan-files" > "$f" && chmod 644 "$f" && plan_put "$f" "$1/$PLAN_REVIEW"
  fi
  [ ! -s "$1/summary.md" ] || { echo; term_text < "$1/summary.md"; } >&2
  cat >&2 <<EOF

Next: edit the plan in $dir, then build it:
  $me --approve $t
Other options: $dir$PLAN_REVIEW
EOF
}

rpi_in() { rm -rf "$1/.ticket-rpi"; cp -R "$HERE/vendor/rpi" "$1/.ticket-rpi"; }  # rpi_in <work>
rpi_out() { rm -rf "$1/.ticket-rpi"; }

UNATTENDED="You run unattended: nobody will answer questions. Where a step says to ask the user, interview them or wait for approval, write the question in the document (under Design Questions where the template has them) with its options and your recommendation, go on with your recommendation, and keep going to the end."

plan_prompt() {  # plan_prompt <ticket> <plan dir>
  printf '%s' "Plan the ticket in $1; write no code. Read .ticket-rpi/SKILL.md: \$SKILLBASE is .ticket-rpi and the task directory is $2. Follow AGENTS.md and the repo's own instruction files where they exist (CLAUDE.md, .github/copilot-instructions.md, README.md); the rules in this prompt still hold. Only the ticket says what to plan. $OTHER_TEXT You own this codebase and will maintain it: prefer designs that reuse, extend or remove existing code over adding new code, and say in the design discussion what you reuse. If the ticket has a \"How we'll know it worked\" section, the outline ends with how that is checked. Run these rpi steps in order, each to the end: create-research-questions, create-research, create-design-discussion, create-structure-outline. $UNATTENDED Change no file outside $2. You have no API keys or secrets here, by design. Last, write .ticket-plan-files in the repository root: one repository path per line for every file the outline creates or changes. Write .ticket-summary.md in the repository root: at most 8 lines, the approach and each open design question with your recommendation."
}

revise_prompt() {  # revise_prompt <ticket> <plan dir>
  printf '%s' "The plan for the ticket in $1 is in $2 and has review comments in .ticket-plan-feedback.md. Read .ticket-rpi/SKILL.md (\$SKILLBASE is .ticket-rpi) and apply the comments with the rpi steps iterate-design-discussion and then iterate-structure-outline. A reviewer's answer settles its design question: move it to Resolved Design Questions. Only the ticket and those comments say what to plan. $OTHER_TEXT $UNATTENDED Write no code and change no file outside $2. Rewrite .ticket-plan-files and .ticket-summary.md in the repository root as before."
}

build_with_plan() {  # build_with_plan <plan dir>: added to the build prompt when a plan exists
  printf '%s' " An agreed plan is in $1: implement it by following .ticket-rpi/references/implement-outline/process.md (\$SKILLBASE is .ticket-rpi), phase by phase. $UNATTENDED Reviewer comments in .ticket-plan-feedback.md, if present, override the documents. If the plan turns out wrong, change the plan documents to match what you built and say why in .ticket-summary.md."
}

# plan_only <work> <base> <plan dir>: the planning session changed nothing outside the plan.
plan_only() {
  local bad
  plain_tree "$1" "$3" || return 1
  # A failed add must fail the step: an empty list would read as "nothing outside the plan".
  if ! bad="$(git -C "$1" add -A 2>&1)" || ! bad="$(git -C "$1" diff --cached --name-only "$2")"; then
    git -C "$1" reset -q 2>/dev/null
    say "the planning session left the work tree so that git cannot stage it: $(printf '%s\n' "$bad" | tail -1 | term_text)"; return 1
  fi
  bad="$(printf '%s\n' "$bad" | grep -v "^$3/" | grep . || true)"
  git -C "$1" reset -q
  [ -z "$bad" ] || { say "the planning session changed files outside $3: $(printf '%s' "$bad" | term_text)"; return 1; }
  [ -n "$(find "$1/$3" -name '*structure-outline*.md' 2>/dev/null)" ] || { say "the planning session wrote no outline in $3"; return 1; }
}

# The open plan PR for a branch in this repo (never a fork's), as
# "number<TAB>url<TAB>approved(0|1)<TAB>built(0|1)", or nothing. A plan PR's title starts with
# "Plan: " until its code is pushed; then it is built. Approved: the label is on, and whoever added
# it last can write to the repo (anyone who can triage could add it).
plan_pr() {  # plan_pr <work> <branch>
  local row n url lab built repo who
  row="$(cd "$1" && gh pr list --head "$2" --state open --json number,url,labels,title,isCrossRepository \
     --jq "[.[] | select(.isCrossRepository | not)][0] | select(.) | [.number, .url,
           ([.labels[].name] | index(\"$PLAN_LABEL\") != null | if . then 1 else 0 end),
           (.title | startswith(\"Plan: \") | if . then 0 else 1 end)] | @tsv")" || return 1
  [ -n "$row" ] || return 0
  IFS=$'\t' read -r n url lab built <<< "$row"
  if [ "$lab" = 1 ]; then
    repo="$(cd "$1" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
    who="$(gh api --paginate "repos/$repo/issues/$n/events" \
      --jq ".[] | select(.event == \"labeled\" and .label.name == \"$PLAN_LABEL\") | .actor.login" 2>/dev/null | tail -1)"
    if [ -z "$who" ] || [ -z "$(plan_writers "$repo" "$who")" ]; then
      lab=0; say "the $PLAN_LABEL label on $url was added by ${who:-someone unknown}, who cannot write to the repo: not counted"
    fi
  fi
  printf '%s\t%s\t%s\t%s\n' "$n" "$url" "$lab" "$built"
}

# plan_seen <work> <pr>: up to when the runner has read the PR's comments: the newest time its own replies
# there name, or 1970. Only a reply by someone who can write to the repo counts: anyone can post the marker.
plan_seen() {
  local repo all writers="" u t
  repo="$(cd "$1" && gh repo view --json nameWithOwner --jq .nameWithOwner)" || return 1
  all="$(gh api --paginate "repos/$repo/issues/$2/comments" \
    --jq '.[] | {u: .user.login, t: (.body | capture("<!-- ticket-to-pr seen=(?<t>[0-9TZ:-]+) -->")? | .t)} | "\(.u)\t\(.t)"' 2>/dev/null)" || return 1
  # shellcheck disable=SC2046  # one login per word
  [ -z "$all" ] || writers="$(plan_writers "$repo" $(printf '%s\n' "$all" | cut -f1 | sort -u))" || return 1
  printf '%s\n' "$all" | while IFS=$'\t' read -r u t; do
    [ -z "$u" ] || ! printf '%s\n' "$writers" | grep -qxF -- "$u" || printf '%s\n' "$t"
  done | sort | tail -1 | grep . || echo 1970-01-01T00:00:00Z
}

# plan_writers [--hostname <host>] <repo> <login>...: the logins that can write to the repo (admin, maintain, write). Fails when
# GitHub could not say for one of them (a login that is no user, 404, cannot).
plan_writers() {
  local routing=()
  if [ "$1" = --hostname ]; then routing=("$1" "$2"); shift 2; fi
  local repo="$1" u p err; shift
  err="$(mktemp)"
  for u in "$@"; do
    if ! p="$(gh api ${routing[@]+"${routing[@]}"} "repos/$repo/collaborators/$u/permission" --jq .permission 2>"$err")"; then
      grep -q 'HTTP 404' "$err" || { rm -f "$err"; return 1; }
      p=""
    fi
    case "$p" in admin|maintain|write) printf '%s\n' "$u" ;; esac
  done
  rm -f "$err"
}

# pr_comments <work> <pr>: the PR's comments since the runner last read them, from people who can write to
# the repo, as markdown in <work>/.ticket-plan-feedback.md for the agent; nobody else's: the agent runs
# unattended. Sets seen to the time of the newest one, which the runner's reply names (plan_seen). Fails
# when GitHub did not answer in full: a comment missed here would count as read.
# The PR's branch is checked out in <work>: a link it holds under the note's name goes first, or it would
# aim the write elsewhere on this Mac.
pr_comments() {
  local since new
  clear_path "$1" .ticket-plan-feedback.md
  since="$(plan_seen "$1" "$2")" && new="$(pr_comments_since "$1" "$2" "$since")" || return 1
  # shellcheck disable=SC2034  # work_ticket's, for the reply
  seen="$(printf '%s\n' "$new" | jq -rs 'map(.at) | max // ""')"
  printf '%s\n' "$new" | jq -r '
    if .kind == "inline" then "### On `\(.path)` line \(.line) (\(.user))\n\n\(.body)\n"
    elif .kind == "review" then "### Review (\(.user))\n\n\(.body)\n"
    else "### Comment (\(.user))\n\n\(.body)\n" end' > "$1/.ticket-plan-feedback.md"
}

# pr_comments_since <work> <pr> <since>: those comments, one JSON object a line: kind, user, at, body, path,
# line. A comment on a line counts from when its review was sent, not from when it was drafted. The
# runner's own comments are left out.
pr_comments_since() {
  local repo reviews inline below all writers
  repo="$(cd "$1" && gh repo view --json nameWithOwner --jq .nameWithOwner)" &&
    reviews="$(gh api --paginate "repos/$repo/pulls/$2/reviews" --jq '.[] | {kind: "review", id} + .' 2>/dev/null)" &&
    inline="$(gh api --paginate "repos/$repo/pulls/$2/comments" --jq '.[] | {kind: "inline"} + .' 2>/dev/null)" &&
    below="$(gh api --paginate "repos/$repo/issues/$2/comments" --jq '.[] | {kind: "comment"} + .' 2>/dev/null)" || return 1
  all="$(printf '%s\n' "$reviews" "$inline" "$below" | jq -cs --arg since "$3" --arg mark "$PLAN_MARK" '
    (map(select(.kind == "review") | {key: (.id | tostring), value: .submitted_at}) | from_entries) as $sent | .[]
    | {kind, user: .user.login, body: (.body // ""), path, line: (.line // .original_line),
       at: ([.submitted_at, .created_at, $sent[.pull_request_review_id // "" | tostring]] | map(strings) | max)}
    | select(.at != null and .at > $since and .body != "" and (.body | startswith($mark) | not))')" || return 1
  [ -n "$all" ] || return 0
  # shellcheck disable=SC2046  # one login per word
  writers="$(plan_writers "$repo" $(printf '%s\n' "$all" | jq -r '.user // empty' | sort -u))" || return 1
  printf '%s\n' "$all" | jq -c --arg ok "$writers" 'select(.user as $u | $ok | split("\n") | index([$u]))'
}

ensure_plan_label() {  # ensure_plan_label <work>
  (cd "$1" && gh label list --search "$PLAN_LABEL" --json name --jq '.[].name' | grep -qx "$PLAN_LABEL") ||
    (cd "$1" && gh label create "$PLAN_LABEL" --color 0E8A16 \
       --description "ticket-to-pr: build this plan on the next run" >/dev/null 2>&1) || true
}

plan_parts() {  # plan_parts <parts dir> <ticket> <in_repo> <tid> <summary> <agent> <risky>: see prbody.sh
  local d="$1" ticket="$2" in_repo="$3" tid="$4" summary="$5" agent="$6" risky="$7"
  mkdir -p "$d"
  pr_draft_note plan > "$d/lead"
  if [ -n "$in_repo" ]; then echo "Plan for \`$in_repo\` · agent: $agent"
  else echo "Plan for a ticket not in the repo · agent: $agent"; echo; echo '<details><summary>Ticket</summary>'; echo; ticket_quote "$ticket" "$ticket"; echo; echo '</details>'; fi > "$d/ticket"
  {
    if [ -s "$summary" ]; then cat "$summary"; else echo "_The agent wrote no summary._"; fi
    echo
    echo "**No code yet.** Read the design discussion and the outline in \`$PLANS/$tid/\`."
    echo
    echo "- To change the plan: comment on it (inline or here), then run the ticket again; the plan is revised."
    echo "- To build it: add the \`$PLAN_LABEL\` label, then run the ticket again. The code lands on this PR."
  } > "$d/summary"
  closes "$ticket" > "$d/closes"
  {
    [ -z "${rule_warnings:-}" ] || printf '%s\n' "$rule_warnings"
    # Paths the agent listed: each as inline code (code_list, prbody.sh), so none is HTML or a mention.
    [ -z "$risky" ] || echo "Needs review because: $(printf '%s\n' "$risky" | code_list words)."
    [ ! -s "${PLAN_DROPPED:-}" ] || echo "Removed from the plan folder, as not plain markdown: $(head -10 "$PLAN_DROPPED" | code_list)."
  } > "$d/note"
  [ -s "$d/note" ] || rm -f "$d/note"
}
