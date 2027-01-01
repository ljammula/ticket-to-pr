#!/usr/bin/env bash
# Copy the ticket-to-pr files into a Go, Python or Node repo. Never overwrites a file that exists
# (but an unedited scripts/check.sh from an older kit, which it brings up to date).
#   --stack go|python|node  which gate to install (default: detected from go.mod, pyproject.toml /
#            requirements.txt / setup.py, or package.json)
#   --make "<targets>"|none  the gate runs these make targets, then the stack's dependency audit.
#            Default: when the repo has a Makefile, `check` (or `lint`) and `test`, or else `verify`
#            or `ci`; none = the kit's own gate for the stack
#   --local  for local/run.sh only: no GitHub Actions workflows. The kit goes in .ticket-to-pr/kit/,
#            ignored by git and never committed (a local kit), unless --commit
#   --commit with --local: put the kit in the repo, to commit and share it (the Actions install always does)
#   --force  replace the workflow stubs (only those)
#   --hook   add a git pre-push hook that runs the gate before every push (in the box with
#            ticket-to-pr --gate-only when the runner is installed, else scripts/check.sh)
#   --update refresh only the kit-owned files (standards, skills, ticket template) in a repo
#            that already has the kit, and its gate while it is an unedited older kit gate;
#            files a repo tunes for itself (an edited gate too) are never touched
#   --check  with --update: change nothing, report what is stale, exit 1 if anything is
#            with --uninstall: change nothing, say what would go
#   --uninstall  take the kit out of a repo: removes the files it added that are unchanged, its
#            AGENTS.md block, .gitignore lines and pre-push hook; keeps and lists anything edited,
#            and never touches tickets, plans or .ticket-to-pr/ settings. Commits nothing
#   --docs <dir>  the repo's docs folder, for the engineering standards (default: where they already
#            are, else doc/ when the repo has doc/ and no docs/, else docs/)
#   --review claude|copilot|codex|none  who reviews PRs (several: copilot,codex). Default claude,
#            none with --local. All use AGENTS.md's Code Review Rules; only claude adds a workflow.
# Run from anywhere:
#   ./install.sh [--local [--commit]] [--stack go|python|node] [--make "<targets>"|none] [--docs <dir>] [--review claude|copilot|codex|none] [--hook] [--force] /path/to/repo
#   ./install.sh --update [--check] /path/to/repo
#   ./install.sh --uninstall [--check] /path/to/repo
set -euo pipefail

force=0; commit_kit=0; hook=0; update=0; uninstall=0; check=0; stack=""; local_only=0; review=""; make_arg="auto"; docs=""
need_value() { [ $# -ge 2 ] || { echo "$1 needs a value" >&2; exit 2; }; }
while [ $# -gt 0 ]; do
  case "$1" in
    --force) force=1; shift ;;
    --hook) hook=1; shift ;;
    --update) update=1; shift ;;
    --uninstall) uninstall=1; shift ;;
    --check) check=1; shift ;;
    --stack) need_value "$@"; stack="$2"; shift 2 ;;
    --local) local_only=1; shift ;;
    --commit) commit_kit=1; shift ;;
    --review) need_value "$@"; review="$2"; shift 2 ;;
    --make) need_value "$@"; make_arg="$2"; shift 2 ;;
    --docs) need_value "$@"; docs="$2"; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
target="${1:?usage: install.sh [--local] [--stack go|python|node] [--hook] [--force] /path/to/repo | install.sh --update [--check] /path/to/repo}"
[ "$check" = 0 ] || [ "$update" = 1 ] || [ "$uninstall" = 1 ] || { echo "--check goes with --update or --uninstall" >&2; exit 2; }
[ "$update$uninstall" != 11 ] || { echo "--update or --uninstall: pick one" >&2; exit 2; }
if [ -z "$review" ]; then
  [ "$local_only" = 1 ] && review=none || review=claude
  # A person at a terminal is asked; an agent or a script gets the default (pass --review to choose).
  if [ "$update$uninstall" = 00 ] && [ -t 0 ] && [ -t 1 ]; then
    printf 'Who reviews PRs? claude, copilot, codex, none, or several (copilot,codex) [%s]: ' "$review"
    read -r answer || answer=""
    [ -z "$answer" ] || review="$(printf '%s' "$answer" | tr -d ' ' | tr '[:upper:]' '[:lower:]')"
  fi
fi
for r in ${review//,/ }; do
  case "$r" in claude|copilot|codex|none) ;; *) echo "--review takes claude, copilot, codex or none (comma-separated)" >&2; exit 2 ;; esac
done
reviews() { case ",$review," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }  # reviews <name>
here="$(cd "$(dirname "$0")" && pwd)"
tpl="$here/template"
git -C "$target" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repo: $target" >&2; exit 1; }  # a worktree has a .git file, not a folder

gen="$(mktemp -d)"; trap 'rm -rf "$gen"' EXIT   # files install.sh writes before copying them

# committed_kit: the repo already has a committed kit: its AGENTS.md block (or the older unmarked
# ticket section), or a scripts/check.sh git tracks.
committed_kit() {
  grep -q -e 'ticket-to-pr:begin' -e '^## How to work a ticket' "$target/AGENTS.md" 2>/dev/null \
    || [ -n "$(git -C "$target" ls-files -- scripts/check.sh 2>/dev/null)" ]
}
# Where the kit goes. A local kit (the default with --local) lives in .ticket-to-pr/kit/, listed in
# .git/info/exclude: nothing is committed, and the runner copies it into each ticket's clone.
# A committed kit (--commit, the Actions install, or a repo that already has one) goes in the repo.
if [ "$update$uninstall" != 00 ]; then
  [ -d "$target/.ticket-to-pr/kit" ] && kit_mode=local || kit_mode=commit
elif [ "$local_only" = 1 ] && [ "$commit_kit" = 0 ] && ! committed_kit; then
  kit_mode=local
else kit_mode=commit; fi
# One kit at a time: the runner, update and uninstall would follow the local one and leave a
# committed one to go stale.
if [ "$kit_mode" = commit ] && [ "$update$uninstall" = 00 ] && [ -d "$target/.ticket-to-pr/kit" ]; then
  echo "this repo has a local kit (.ticket-to-pr/kit/): to commit the kit instead, first" >&2
  echo "  $0 --uninstall $target   (removes only the local kit; your tickets stay)" >&2
  echo "then install again with --commit (and copy over any edits you made to the local kit's files)." >&2
  exit 1
fi
if [ "$kit_mode" = local ]; then
  dest="$target/.ticket-to-pr/kit"
  ign_file="$(git -C "$target" rev-parse --git-path info/exclude)"; case "$ign_file" in /*) ;; *) ign_file="$target/$ign_file" ;; esac
  ign_label=exclude
else dest="$target"; ign_file="$target/.gitignore"; ign_label=.gitignore; fi

# The docs folder: --docs, else where the standards already are (an update), else doc/ when the
# repo uses it, else docs/. The template says docs/; a copy of it says the repo's folder.
if [ -z "$docs" ]; then
  found="$(cd "$dest" 2>/dev/null && find . -maxdepth 3 -name engineering-standards.md -not -path './node_modules/*' -not -path './vendor/*' 2>/dev/null | sort | head -1)" || found=""
  if [ -n "$found" ]; then docs="$(dirname "${found#./}")"
  elif [ -d "$target/doc" ] && [ ! -d "$target/docs" ]; then docs=doc
  else docs=docs; fi
fi
docs="${docs%/}"
case "/$docs/" in */../*|*/./*|//) echo "--docs takes a folder inside the repo, such as doc or docs" >&2; exit 2 ;; esac
case "$docs" in /*|*[!A-Za-z0-9_./-]*) echo "--docs takes a folder inside the repo, such as doc or docs" >&2; exit 2 ;; esac
if [ "$docs" != docs ]; then
  rendered="$gen/template"; mkdir -p "$rendered"
  cp -R "$tpl/." "$rendered/"
  mv "$rendered/docs" "$rendered/.docs"; mkdir -p "$(dirname "$rendered/$docs")"; mv "$rendered/.docs" "$rendered/$docs"
  find "$rendered" -type f -exec sed -i.bak -e "s#docs/engineering-standards\.md#$docs/engineering-standards.md#g" \
    -e "s#docs/design-guide#$docs/design-guide#g" {} + && find "$rendered" -name '*.bak' -delete
  tpl="$rendered"
fi
[ "$kit_mode" != local ] || echo "kit       .ticket-to-pr/kit/, a local kit: the paths below are inside it, ignored by git"
echo "docs      $docs/ (the standards: $docs/engineering-standards.md)"

# Files the kit owns: the same in every repo, so --update may replace them. Everything else
# (.golangci.yml, AGENTS.md, CI, settings) is tuned per repo and left alone; scripts/check.sh too,
# once edited (gate_state: an unedited one is the kit's, of some version).
KIT_OWNED=(
  "$docs/engineering-standards.md"
  .agents/skills/tdd/SKILL.md
  .agents/skills/before-done/SKILL.md
  backlog/TEMPLATE.md
  backlog/README.md
)

# Lines the kit adds to a repo's .gitignore: the runner's scratch files, and plans waiting for
# review in .ticket-to-pr/plans/ (a build never commits a plan; backlog/plans/ is where they waited
# before, and the runner moves one waiting there).
# A local kit instead lists its folder and the tickets' in .git/info/exclude (this clone only).
if [ "$kit_mode" = local ]; then IGNORED=(/.ticket-to-pr/ /backlog/)
else IGNORED=(.ticket-summary.md .ticket-gate.log .ticket.md coverage.out .ticket-to-pr/plans/ backlog/plans/); fi
ignore_lines() {  # ignore_lines <check 0|1>: add the missing lines, or report them; 1 if any were missing
  local line missing=0
  [ "$1" = 1 ] || { mkdir -p "$(dirname "$ign_file")"; touch "$ign_file"; }
  for line in "${IGNORED[@]}"; do
    grep -qxF "$line" "$ign_file" 2>/dev/null && continue
    missing=1
    if [ "$1" = 1 ]; then echo "missing   $ign_label line $line"; else echo "$line" >> "$ign_file"; echo "ignored   $line ($ign_label)"; fi
  done
  return "$missing"
}

# repo_lint_config: the repo's own golangci-lint config, if it has one. It wins over the kit's:
# the kit's .golangci.yml goes only where the repo has none (a local kit's copy would replace it).
repo_lint_config() {
  local f
  for f in .golangci.yml .golangci.yaml .golangci.toml .golangci.json; do
    [ ! -e "$target/$f" ] || { echo "$f"; return 0; }
  done
}

detect_stack() {
  local found=""
  [ -f "$target/go.mod" ] && found="$found go"
  { [ -f "$target/pyproject.toml" ] || [ -f "$target/setup.py" ] || ls "$target"/requirements*.txt >/dev/null 2>&1; } && found="$found python"
  [ -f "$target/package.json" ] && found="$found node"
  found="${found# }"
  case "$found" in go|python|node) echo "$found" ;;
    *) echo "cannot tell the stack (found: ${found:-nothing} at the top level): pass --stack go|python|node" >&2; exit 2 ;;
  esac
}

# render_make <template> <targets> <stack> <record 1|0>: a make gate from a version of the kit's
# stacks/make/check.sh; with 1, the line recording the targets it was installed with, so uninstall
# and update can tell an edited MAKE_TARGETS from the kit's copy (installs before it had none).
render_make() {
  sed -e "s|@TARGETS@|$2|" -e "s|@STACK@|$3|" "$1" | if [ "$4" = 1 ]; then
    awk -v t="$2" '{ print } /^MAKE_TARGETS=/ && !n++ { print "# installed with MAKE_TARGETS=\"" t "\" (ticket-to-pr uninstall compares with it)" }'
  else cat; fi
}
make_gate() { render_make "$here/stacks/make/check.sh" "$1" "$2" 1 > "$3"; }  # make_gate <targets> <stack> <out>

# gate_versions <kit path>: "<commit> <blob>" for each version of a kit file in this checkout's
# history, newest first (none when the kit is not a git checkout; the blob is empty where it went).
gate_versions() {
  local c
  { git -C "$here" log --format=%h -- "$1" 2>/dev/null || true; } | while read -r c; do
    echo "$c $(git -C "$here" rev-parse -q --verify "$c:./$1" 2>/dev/null)"   # ./: the kit may sit in a bigger repo
  done
}
# first_version <kit path> <blob>: the newest commit whose version of the file is that blob, or nothing.
# Reads all of gate_versions: an awk that exits at the first match closes the pipe while the loop still
# writes, and under pipefail the writer's SIGPIPE ends the script with 141.
first_version() { gate_versions "$1" | awk -v h="$2" '$2 == h && c == "" { c = $1 } END { if (c != "") print c }'; }
kit_at() {  # kit_at <kit path>: the commit of its current version
  local c; c="$(git -C "$here" log -1 --format=%h -- "$1" 2>/dev/null)" || c=""
  echo "${c:-this kit}"
}

# gate_state <check.sh> <stack guess>: what an installed gate is, against every version of the kit's
# gates. Sets G_STATE: current; stale (an unedited past version, which update replaces); edited
# (anything else, which update only reports). G_KIND: go, python, node or make (the guess when no
# version matched). G_OLD, G_NEW: the kit commits of the file's version and the current one.
# G_CUR: the current kit's gate for this file, written to $gen/gate-now (none for an unknown stack).
gate_state() {
  local f="$1" k c b t gs rec=0 h
  G_STATE=edited G_KIND="" G_OLD="" G_NEW="" G_CUR=""
  if grep -q '^MAKE_TARGETS=' "$f"; then
    G_KIND="make"; G_NEW="$(kit_at stacks/make/check.sh)"
    gs="$(sed -n 's/^STACK="\([^"]*\)".*/\1/p' "$f" | head -1)"
    # The targets it was installed with: from its record, else (an install before it) its own line.
    if grep -q '^# installed with MAKE_TARGETS="' "$f"; then
      rec=1; t="$(sed -n 's/^# installed with MAKE_TARGETS="\(.*\)" (ticket-to-pr uninstall compares with it)$/\1/p' "$f" | head -1)"
    else t="$(sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p' "$f" | head -1)"; fi
    case "$t$gs" in *[!A-Za-z0-9_./\ -]*) return 0 ;; esac   # not what install.sh writes: edited
    make_gate "$t" "$gs" "$gen/gate-now"; G_CUR="$gen/gate-now"
    render_make "$here/stacks/make/check.sh" "$t" "$gs" "$rec" | cmp -s - "$f" && { G_STATE=current; return 0; }
    while read -r c b; do
      [ -n "$b" ] || continue
      git -C "$here" cat-file blob "$b" > "$gen/gate-old"
      render_make "$gen/gate-old" "$t" "$gs" "$rec" | cmp -s - "$f" && { G_STATE=stale G_OLD="$c"; return 0; }
    done < <(gate_versions stacks/make/check.sh)
    return 0
  fi
  for k in go python node; do
    cmp -s "$here/stacks/$k/check.sh" "$f" && { G_STATE=current G_KIND=$k G_NEW="$(kit_at "stacks/$k/check.sh")"; return 0; }
  done
  h="$(git hash-object "$f")"
  for k in go python node; do
    c="$(first_version "stacks/$k/check.sh" "$h")"
    [ -z "$c" ] || { G_STATE=stale G_KIND=$k G_OLD="$c" G_NEW="$(kit_at "stacks/$k/check.sh")"; cp "$here/stacks/$k/check.sh" "$gen/gate-now"; G_CUR="$gen/gate-now"; return 0; }
  done
  G_KIND="$2"
  case "$2" in go|python|node) G_NEW="$(kit_at "stacks/$2/check.sh")"; cp "$here/stacks/$2/check.sh" "$gen/gate-now"; G_CUR="$gen/gate-now" ;; esac
}

# gate_diff <check.sh>: after gate_state, one command that shows how it differs from the kit's gate.
# Pasted into a shell: paths go through %q, and targets only when they are what install.sh writes.
gate_diff() {
  local t gs
  t="$(sed -n 's/^MAKE_TARGETS="\(.*\)"$/\1/p' "$1" | head -1)"; gs="$(sed -n 's/^STACK="\([^"]*\)".*/\1/p' "$1" | head -1)"
  case "$G_KIND" in
    make) case "$t$gs" in
            *[!A-Za-z0-9_./\ -]*) printf 'diff -u %q %q' "$here/stacks/make/check.sh" "$1" ;;
            *) printf "sed -e 's|@TARGETS@|%s|' -e 's|@STACK@|%s|' %q | diff -u %q -" "$t" "$gs" "$here/stacks/make/check.sh" "$1" ;;
          esac ;;
    go|python|node) printf 'diff -u %q %q' "$1" "$here/stacks/$G_KIND/check.sh" ;;
  esac
}

# kit_was <rel>: the kit's copies of a template file, from every version in the kit's history (an
# unedited install from an older kit counts too), in $gen/was/, rendered for --docs as tpl is. The
# kit's skills were in .claude/skills before .agents/skills.
kit_was() {
  local rel="$1" trel="$1" c b n=0
  case "$rel" in "$docs"/*) trel="docs/${rel#"$docs"/}" ;; esac
  rm -rf "${gen:?}/was"; mkdir -p "$gen/was"
  while read -r c b; do
    [ -n "$b" ] || continue
    n=$((n + 1)); git -C "$here" cat-file blob "$b" > "$gen/was/$n"
    [ "$docs" = docs ] || sed -i.bak -e "s#docs/engineering-standards\.md#$docs/engineering-standards.md#g" -e "s#docs/design-guide#$docs/design-guide#g" "$gen/was/$n"
    echo "$gen/was/$n"
  done < <(gate_versions "template/$trel"; case "$trel" in (.agents/skills/*) gate_versions "template/.claude/${trel#.agents/}" ;; esac)
}

# The kit's skills live in .agents/skills, with .claude/skills a link to it, so that every agent lists
# them. The repo's own skills are never moved or overwritten here: install says what to run.
SKILLS=(tdd before-done)
# kit_skill <name> <file>: the file is the kit's copy of that skill, of this version or an older one.
kit_skill() {
  local w
  [ -f "$2" ] || return 1
  cmp -s "$tpl/.agents/skills/$1/SKILL.md" "$2" && return 0
  while IFS= read -r w; do cmp -s "$w" "$2" && return 0; done < <(kit_was ".agents/skills/$1/SKILL.md")
  return 1
}

# skills_free: stop, before anything is changed, when .agents/skills leads out of the repo or holds a
# tdd or before-done that the kit did not write (--check only names that one, and reports on).
skills_free() {
  local n d top
  top="$(cd "$target" && pwd -P)"
  for d in .agents .agents/skills .agents/skills/tdd .agents/skills/before-done; do
    [ -e "$dest/$d" ] || [ -L "$dest/$d" ] || continue
    case "$(cd "$dest/$d" 2>/dev/null && pwd -P)/" in "$top"/*) ;; *) echo "stopped: $d is not a folder of this repo; the kit's skills go there. Nothing was changed." >&2; exit 1 ;; esac
  done
  [ "$kit_mode" = commit ] || return 0   # a local kit's folder is the kit's alone: update puts its files right
  for n in "${SKILLS[@]}"; do
    d="$dest/.agents/skills/$n/SKILL.md"
    if { [ -e "$d" ] || [ -L "$d" ]; } && ! kit_skill "$n" "$d"; then
      if [ "$check" = 1 ]; then echo "edited    .agents/skills/$n/SKILL.md is not the kit's copy: --update stops until you rename yours, or delete an edited copy of the kit's"; continue; fi
      echo "stopped: .agents/skills/$n/SKILL.md is not the kit's copy, and the kit's goes there. Rename yours; or delete it if it is an edited copy of the kit's, and this puts the kit's back. Nothing was changed." >&2
      hist_note >&2; exit 1
    fi
  done
}

# old_skills <check 0|1>: the kit's unedited copies out of .claude/skills, where older kits put them.
old_skills() {
  local n f old="$dest/.claude/skills"
  ! [ "$old" -ef "$dest/.agents/skills" ] || return 0
  for n in "${SKILLS[@]}"; do
    f="$old/$n/SKILL.md"; [ -e "$f" ] || continue
    if [ -L "$dest/.claude" ] || [ -L "$old" ] || [ -L "$old/$n" ] || [ -L "$f" ] || { [ "$kit_mode" = commit ] && ! kit_skill "$n" "$f"; }; then
      echo "kept      .claude/skills/$n/SKILL.md (not the kit's copy, and Claude lists it: remove it by hand for the one in .agents/skills)"
    elif [ "$1" = 0 ]; then
      rm -f "${old:?}/${n:?}/SKILL.md"; rmdir "${old:?}/${n:?}" 2>/dev/null || true; echo "removed   .claude/skills/$n/SKILL.md (now in .agents/skills)"
    fi
  done
  [ "$1" = 1 ] || rmdir "${dest:?}/.claude/skills" "${dest:?}/.claude" 2>/dev/null || true
}

# move_skills: the commands that move the repo's own skills to .agents/skills, and link .claude/skills there.
move_skills() {
  local f n names="" taken="" old="$dest/.claude/skills"
  while IFS= read -r f; do
    n="${f##*/}"
    if [ -e "$dest/.agents/skills/$n" ] || [ -L "$dest/.agents/skills/$n" ]; then taken="$taken $n"; else names="$names $(printf '%q' ".claude/skills/$n")"; fi
  done < <(find "$old" -mindepth 1 -maxdepth 1 | sort)
  echo "kept      .claude/skills (the repo's own skills). To share them with every agent, move them in this repo:"
  [ -z "$taken" ] || echo "          first rename or delete what .agents/skills has too:$taken; then run --update again for the commands"
  [ -n "$taken" ] || echo "            mv$names .agents/skills/ && rmdir .claude/skills && ln -s ../.agents/skills .claude/skills"
}

# link_skills: .claude/skills as a link to .agents/skills, where the repo has no skills of its own in it;
# else the commands that move them. A local kit has none: it is not where an agent looks.
link_skills() {
  local old="$dest/.claude/skills"
  [ "$kit_mode" = commit ] && ! [ "$old" -ef "$dest/.agents/skills" ] || return 0
  if [ -L "$dest/.claude" ] || [ -L "$old" ] || { [ -e "$old" ] && [ ! -d "$old" ]; }; then
    echo "kept      .claude/skills (it leads elsewhere, so Claude does not list the skills in .agents/skills by itself)"
  elif [ -z "$(find "$old" -mindepth 1 -maxdepth 1 2>/dev/null | head -1)" ]; then
    [ ! -d "$old" ] || rmdir "${dest:?}/.claude/skills"
    mkdir -p "$dest/.claude"; ln -s ../.agents/skills "$old"; echo "linked    .claude/skills to .agents/skills"
  else move_skills; fi
}

# claude_reads: a warning when the repo's CLAUDE.md does not bring in AGENTS.md: Claude then reads only CLAUDE.md.
claude_reads() {
  local c="$target/CLAUDE.md"
  [ -f "$c" ] || return 0
  if [ "$c" -ef "$target/AGENTS.md" ] || grep -qE '(^|[[:space:]])@(\./)?AGENTS\.md' "$c"; then return 0; fi
  echo "warning   CLAUDE.md does not bring in AGENTS.md, so Claude Code run by hand never reads it: add a line @AGENTS.md"
}

# hist_note: why an unedited file from an older kit may not be recognised (it is matched against the
# kit's git history), or nothing when the kit has its whole history.
hist_note() {
  if ! git -C "$here" rev-parse --git-dir >/dev/null 2>&1; then
    echo "          (this kit is not a git checkout: an unedited file from an older kit is not recognised; get the kit with git clone)"
  elif [ "$(git -C "$here" rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    printf '          (this kit is a shallow clone: an unedited file from an older kit may not be recognised; matching needs its history: git -C %q fetch --unshallow)\n' "$here"
  fi
}

# add_config <check 0|1>: the repo's runner settings, .ticket-to-pr/config (local/lib/config.sh): the
# template's copy, every setting commented out, so the repo follows yours (global_config) until a line
# is set. In the repo itself (beside a local kit, not in it). Never replaced once there: the repo's
# own. 1 when it was missing.
add_config() {
  local dst="$target/.ticket-to-pr/config"
  if [ -e "$dst" ] || [ -L "$dst" ]; then echo "kept      .ticket-to-pr/config (the repo's own settings)"; return 0; fi
  if [ "$1" = 1 ]; then echo "missing   .ticket-to-pr/config"; return 1; fi
  mkdir -p "$target/.ticket-to-pr"; cp "$tpl/.ticket-to-pr/config" "$dst"
  echo "added     .ticket-to-pr/config (this repo's runner settings, all commented out: it follows yours below)"
  return 1
}

# global_config: your own settings for every repo, ${XDG_CONFIG_HOME:-~/.config}/ticket-to-pr/config,
# written once from the same template when it is missing (a local install or update); never replaced.
global_config() {
  local g="${XDG_CONFIG_HOME:-$HOME/.config}/ticket-to-pr/config"
  if [ -e "$g" ] || [ -L "$g" ]; then echo "kept      $g (your settings for every repo)"; return 0; fi
  mkdir -p "$(dirname "$g")" && cp "$tpl/.ticket-to-pr/config" "$g" \
    && echo "added     $g (your settings for every repo, all commented out)" \
    || echo "skipped   $g (could not write it; the runner works without it)"
}

# config_kits <file>: whether <file> is the kit's .ticket-to-pr/config as install.sh wrote it, of this
# kit version or an older one (unedited: uninstall takes it).
config_kits() {
  local h
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  cmp -s "$tpl/.ticket-to-pr/config" "$1" && return 0
  h="$(git hash-object "$1")"
  gate_versions template/.ticket-to-pr/config | awk -v h="$h" '$2 == h { f = 1 } END { exit !f }'
}

# make_files <repo> <makefile>: it and the files it includes (include, -include, sinclude), a few
# levels deep. Paths with make variables are skipped: reading them would mean running make.
make_files() {
  local repo="$1" files=("$2") i=0 w g ws
  while [ "$i" -lt "${#files[@]}" ] && [ "$i" -lt 50 ]; do
    echo "${files[$i]}"
    read -ra ws <<< "$(sed -nE 's/^[[:space:]]*(-|s)?include[[:space:]]+//p' "${files[$i]}" | sed 's/#.*//' | tr '\n' ' ')"
    for w in ${ws[@]+"${ws[@]}"}; do
      case "$w" in *'$'*|/*|*..*) continue ;; esac
      for g in "$repo"/$w; do   # unquoted $w: a glob such as mk/*.mk, as make reads it
        [ -f "$g" ] || continue
        case " ${files[*]} " in *" $g "*) ;; *) files+=("$g") ;; esac
      done
    done
    i=$((i + 1))
  done
}

# make_targets <repo>: the gate's make targets from the top-level Makefile, as the --make default
# picks them; nothing when there is no Makefile or no such target. Reads the file, runs no make.
make_targets() {
  local mf="" t have out=""
  for t in GNUmakefile makefile Makefile; do [ -f "$1/$t" ] && { mf="$1/$t"; break; }; done  # make's own order
  [ -n "$mf" ] || return 0
  have=" $(make_files "$1" "$mf" | while read -r f; do grep -hoE '^[A-Za-z0-9][A-Za-z0-9_./ -]*:([^=]|$)' "$f"; done | sed 's/:.*//' | tr '\n' ' ') "
  has() { case "$have" in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
  if has check; then out="check"; elif has lint; then out="lint"; fi
  has test && out="${out:+$out }test"
  if [ -z "$out" ]; then for t in verify ci; do has "$t" && { out="$t"; break; }; done; fi
  echo "$out"
}

if [ "$update" = 1 ]; then
  [ -f "$dest/scripts/check.sh" ] || { echo "no kit in $target: run install.sh without --update first" >&2; exit 1; }
  skills_free
  changed=0 said=0
  # An update that ends early for any reason but the deliberate exits below says so.
  # shellcheck disable=SC2329  # runs from the EXIT trap below
  on_exit() { local s=$?; [ "$s" = 0 ] || [ "$said" = 1 ] || echo "install.sh --update stopped early (status $s) before it finished; nothing says why, so run it again with bash -x" >&2; rm -rf "$gen"; }
  trap on_exit EXIT
  for rel in "${KIT_OWNED[@]}"; do
    src="$tpl/$rel"; dst="$dest/$rel"
    if [ "$check" = 1 ] && [ ! -e "$dst" ] && [ "${rel#.agents/}" != "$rel" ] && cmp -s "$src" "$dest/.claude/${rel#.agents/}"; then
      echo "current   .claude/${rel#.agents/} (--update moves it to .agents/skills)"   # both places work
    elif [ ! -e "$dst" ]; then
      changed=1
      if [ "$check" = 1 ]; then echo "missing   $rel"; else mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"; echo "added     $rel"; fi
    elif ! cmp -s "$src" "$dst"; then
      changed=1
      if [ "$check" = 1 ]; then echo "stale     $rel"; else cp "$src" "$dst"; echo "updated   $rel"; fi
    else
      echo "current   $rel"
    fi
  done
  old_skills "$check"
  [ "$check" = 1 ] || link_skills
  claude_reads
  ignore_lines "$check" || changed=1
  add_config "$check" || changed=1
  [ "$check" = 1 ] || [ "$kit_mode" != local ] || global_config
  own="$(repo_lint_config)"
  if [ "$kit_mode" = local ] && [ -n "$own" ] && [ -f "$dest/.golangci.yml" ]; then
    changed=1   # the runner copies the kit over the clone: this copy would replace the repo's config
    if [ "$check" = 1 ]; then echo "stale     .golangci.yml (the repo has its own $own)"
    else rm -f "$dest/.golangci.yml"; echo "removed   .golangci.yml from the local kit (the repo has its own $own, which the gate uses)"; fi
  fi
  if grep -q 'ticket-to-pr:begin' "$dest/AGENTS.md" 2>/dev/null; then
    tmp="$(mktemp)"
    awk -v blk="$tpl/AGENTS-ticket-section.md" '
      /ticket-to-pr:begin/ { while ((getline l < blk) > 0) if (l ~ /ticket-to-pr:begin/ || inblk) { inblk = 1; print l; if (l ~ /ticket-to-pr:end/) inblk = 0 }; skip = 1; next }
      /ticket-to-pr:end/ { skip = 0; next }
      !skip { print }' "$dest/AGENTS.md" > "$tmp"
    if cmp -s "$tmp" "$dest/AGENTS.md"; then echo "current   AGENTS.md ticket-to-pr block"; rm -f "$tmp"
    elif [ "$check" = 1 ]; then echo "stale     AGENTS.md ticket-to-pr block"; rm -f "$tmp"; changed=1
    else mv "$tmp" "$dest/AGENTS.md"; echo "updated   AGENTS.md ticket-to-pr block"; changed=1; fi
  else
    echo "differs   AGENTS.md (no ticket-to-pr block markers; update its ticket section by hand)"
  fi
  noted=""     # hist_note said once
  st="$stack"   # detect_stack exits on a mixed repo: then no stack to compare an edited gate with
  [ -n "$st" ] || st="$(detect_stack 2>/dev/null)" || st=""
  # The gate: one install.sh wrote and nobody edited (a past version of the kit's, a make gate with
  # the targets it was installed with) is replaced by the current one; an edited gate is only reported.
  gate_state "$dest/scripts/check.sh" "$st"
  case "$G_STATE" in
    current) echo "current   scripts/check.sh" ;;
    stale) changed=1
      if [ "$check" = 1 ]; then echo "stale     scripts/check.sh (kit $G_OLD, current $G_NEW)"
      else cp "$G_CUR" "$dest/scripts/check.sh"; chmod +x "$dest/scripts/check.sh"; echo "updated   scripts/check.sh (kit $G_OLD, now $G_NEW; it was unedited)"; fi ;;
    *) if [ -n "$G_CUR" ]; then
         echo "edited    scripts/check.sh (edited, behind the kit: update leaves it; see what the kit's gate has that it lacks: $(gate_diff "$(cd "$dest/scripts" && pwd)/check.sh"))"
       else echo "edited    scripts/check.sh (not a kit gate: update leaves it)"; fi
       noted=1; hist_note ;;
  esac
  # Other files each repo tunes: compare with the template, and only report.
  for rel in .golangci.yml .claude/settings.json; do
    src="$tpl/$rel"
    case "$rel" in
      .golangci.yml) [ "$st" = go ] || continue ;;
    esac
    if [ -e "$dest/$rel" ] && ! cmp -s "$src" "$dest/$rel"; then
      echo "differs   $rel (tuned per repo; compare with ${src#"$here"/} by hand)"
      if [ "$rel" = .claude/settings.json ] && ! grep -qF '.agents/skills/**' "$dest/$rel"; then
        echo "          its deny list lacks Edit and Write for .agents/skills/** and .agents/rules/**: add the four"
      fi
    fi
  done
  # The Actions stubs are the repo's own files: one still as an older kit wrote it is replaced, as the
  # gate is (gate_versions); an edited one is only named where it lacks what the kit's now has.
  for src in "$tpl"/.github/workflows/*.yml; do
    rel=".github/workflows/${src##*/}"; w="$target/$rel"
    if [ "$kit_mode" = local ] || [ ! -f "$w" ] || cmp -s "$src" "$w"; then continue; fi
    h="$(git hash-object "$w")"; c="$(first_version "template/$rel" "$h")"
    if [ -n "$c" ]; then changed=1
      if [ "$check" = 1 ]; then echo "stale     $rel (kit $c, current $(kit_at "template/$rel"))"
      else cp "$src" "$w"; echo "updated   $rel (kit $c, now $(kit_at "template/$rel"); it was unedited)"; fi
    elif [ "$rel" = .github/workflows/ticket.yml ] && ! grep -q 'inputs\.model' "$w"; then
      echo "old       $rel (no model input; copy the agent options and model from template/$rel by hand)"
    elif [ "$rel" = .github/workflows/claude.yml ] && ! grep -qF "'<!-- ticket-to-pr'" "$w"; then
      echo "old       $rel (runs @claude on draft PRs and on the runner's own comments, with the repo's secrets; copy its ready job from template/$rel by hand)"
    else continue; fi
    # Only a file matched to no kit version may be one a shallow kit could not see.
    [ -n "$c" ] || [ -n "$noted" ] || { noted=1; hist_note; }
  done
  # A local kit is ignored, never committed: there is nothing to review in a PR.
  if [ "$check" = 1 ]; then
    if [ "$changed" = 1 ]; then echo; said=1; echo "Stale: run install.sh --update $target$([ "$kit_mode" = local ] || echo ', then review and open a PR')."; exit 1; fi
    echo; echo "Kit files are current."
  elif [ "$changed" = 1 ] && [ "$kit_mode" = local ]; then
    echo; echo "Done: the local kit in .ticket-to-pr/kit/ is updated. It is never committed, so there is nothing to commit."
  elif [ "$changed" = 1 ]; then
    echo; echo "Review with git diff, then commit on a branch and open a PR."
  fi
  exit 0
fi

# A local kit goes whole: it is the kit's folder, never committed. Your tickets, plans and runner
# settings in .ticket-to-pr/ and backlog/ stay, and stay ignored while anything is left there.
if [ "$uninstall" = 1 ] && [ "$kit_mode" = local ]; then
  # Its gate is tuned per repo: an edited one stays, and is listed, as in a committed kit.
  keep=""
  if [ -f "$dest/scripts/check.sh" ]; then
    keep=scripts/check.sh
    gate_state "$dest/scripts/check.sh" ""
    [ "$G_STATE" = edited ] || keep=""   # the kit's gate, of this version or an older one
  fi
  # The settings file install.sh wrote goes when unedited; yours stays, and keeps the folder ignored.
  cfg="$target/.ticket-to-pr/config" cfg_goes=0
  if config_kits "$cfg"; then
    cfg_goes=1
    if [ "$check" = 1 ]; then echo "would remove .ticket-to-pr/config (unedited)"; else rm -f "$cfg"; echo "removed   .ticket-to-pr/config (unedited)"; fi
  elif [ -e "$cfg" ] || [ -L "$cfg" ]; then echo "kept      .ticket-to-pr/config (your settings: remove it by hand if you are done with them)"; fi
  # The repo's own check and its helpers, beside the gate: git has no copy of them.
  own="$(cd "$dest/scripts" 2>/dev/null && find . -type f ! -path ./check.sh | sed 's#^\./##' | sort)" || own=""
  [ -z "$own" ] || printf '%s\n' "$own" | sed 's#^#kept      .ticket-to-pr/kit/scripts/#'
  if [ "$check" = 1 ]; then echo "would remove .ticket-to-pr/kit/ (the local kit${keep:+, but its edited $keep})"
  else
    [ -n "$keep" ] || rm -f "$dest/scripts/check.sh"
    [ -z "$keep$own" ] || mv "$dest/scripts" "$gen/kept-scripts"
    rm -rf "$dest"; echo "removed   .ticket-to-pr/kit/ (the local kit${keep:+, but its edited $keep})"
    [ -z "$keep$own" ] || { mkdir -p "$dest"; mv "$gen/kept-scripts" "$dest/scripts"; }
    rmdir "$target/.ticket-to-pr" 2>/dev/null || true
  fi
  [ -z "$keep" ] || echo "kept      .ticket-to-pr/kit/$keep (not the kit's copy: edited since install; remove it by hand if you want)"
  for line in "${IGNORED[@]}"; do
    grep -qxF "$line" "$ign_file" 2>/dev/null || continue
    dir="$target/${line//\//}"
    if [ -n "$(find "$dir" -mindepth 1 -maxdepth 1 ! -name kit ! -path "$([ "$cfg_goes" = 1 ] && echo "$cfg" || echo /)" 2>/dev/null | head -1)" ]; then echo "kept      $ign_label line $line (${line#/} has your files)"; continue; fi
    if [ -n "$keep$own" ] && [ "$line" = /.ticket-to-pr/ ]; then echo "kept      $ign_label line $line (the repo's own gate files are there)"; continue; fi
    if [ "$check" = 1 ]; then echo "would drop $ign_label line $line"
    else grep -vxF "$line" "$ign_file" > "$gen/exclude" || true; cp "$gen/exclude" "$ign_file"; echo "dropped   $ign_label line $line"; fi
  done
  echo; [ "$check" = 1 ] && echo "Nothing changed (--check)." || echo "Done. Nothing was committed, so there is nothing to commit."
  exit 0
fi

if [ "$uninstall" = 1 ]; then
  [ -f "$dest/scripts/check.sh" ] || grep -q 'ticket-to-pr:begin' "$dest/AGENTS.md" 2>/dev/null \
    || { echo "no kit in $target (no scripts/check.sh, no ticket-to-pr block in AGENTS.md)" >&2; exit 1; }
  kept=0; top="$(cd "$target" && pwd -P)"
  inside() {  # inside <rel>: its folder is in this repo, not behind a link that leads out of it
    case "$(cd "$(dirname "$dest/$1")" 2>/dev/null && pwd -P)/" in "$top"/*) ;; *) return 1 ;; esac
  }
  gone() {  # gone <rel>: remove a file the kit put there, or say it would
    if ! inside "$1"; then echo "kept      $1 (a link leads out of this repo to it)"; kept=1
    elif [ "$check" = 1 ]; then echo "would remove $1"; else rm -f "$dest/$1"; echo "removed   $1"; fi
  }
  drop() {  # drop <rel> <the kit's copy>...: remove <rel> when it matches one of them, else keep it
    local rel="$1" want; shift
    [ -e "$dest/$rel" ] || return 0
    for want in "$@"; do
      if [ -f "$want" ] && cmp -s "$want" "$dest/$rel"; then gone "$rel"; return 0; fi
    done
    echo "kept      $rel (not the kit's copy: yours, or edited since install; remove it by hand if you want)"; kept=1
  }
  # The template's files (workflow stubs, skills, standards, backlog template, settings, lint config).
  while read -r rel; do
    was=(); while IFS= read -r w; do was+=("$w"); done < <(kit_was "$rel")
    drop "$rel" "$tpl/$rel" ${was[@]+"${was[@]}"}
  done < <(cd "$tpl" && find . -type f ! -name AGENTS-ticket-section.md | sed 's#^\./##' | sort)
  # The skills where older kits put them, and the link, unless the repo's own skills are behind it.
  if ! [ "$dest/.claude/skills" -ef "$dest/.agents/skills" ]; then
    for n in "${SKILLS[@]}"; do
      if [ ! -L "$dest/.claude/skills" ] && kit_skill "$n" "$dest/.claude/skills/$n/SKILL.md"; then gone ".claude/skills/$n/SKILL.md"; else drop ".claude/skills/$n/SKILL.md"; fi
    done
  fi
  if [ "$(readlink "$dest/.claude/skills")" = ../.agents/skills ]; then
    own="$(cd "$dest/.agents/skills" 2>/dev/null && find . ! -type d | while IFS= read -r f; do
      n="${f#./}"; n="${n%%/*}"; { [ "$f" = "./$n/SKILL.md" ] && case " ${SKILLS[*]} " in (*" $n "*) kit_skill "$n" "$dest/.agents/skills/$n/SKILL.md" ;; (*) false ;; esac; } || echo "$f"
    done)" || own=""
    if [ -n "$own" ]; then echo "kept      .claude/skills (a link to your skills in .agents/skills)"; else gone .claude/skills; fi
  fi
  # The gate: a stack's, or a make gate as install.sh wrote it, of this kit version or an older one.
  if [ -f "$dest/scripts/check.sh" ]; then
    gate_state "$dest/scripts/check.sh" ""
    if [ "$G_STATE" = edited ]; then drop scripts/check.sh; else drop scripts/check.sh "$dest/scripts/check.sh"; fi
  fi
  echo '@AGENTS.md' > "$gen/CLAUDE.md"; drop CLAUDE.md "$gen/CLAUDE.md"
  # AGENTS.md: take out the kit's block (and the blank line before it); the file goes too when only
  # the stub install.sh wrote is left.
  if grep -q 'ticket-to-pr:begin' "$dest/AGENTS.md" 2>/dev/null; then
    awk '{ line[NR] = $0 } END {
           for (i = 1; i <= NR; i++) {
             if (line[i] ~ /ticket-to-pr:begin/) { if (n && out[n] == "") n--; skip = 1 }
             if (!skip) out[++n] = line[i]
             if (line[i] ~ /ticket-to-pr:end/) skip = 0
           }
           for (i = 1; i <= n; i++) print out[i] }' "$dest/AGENTS.md" > "$gen/AGENTS.md"
    printf '# AGENTS.md\n\nDescribe the repo, its layout and its commands here.\n' > "$gen/stub.md"
    if cmp -s "$gen/AGENTS.md" "$gen/stub.md" || [ ! -s "$gen/AGENTS.md" ]; then gone AGENTS.md
    elif [ "$check" = 1 ]; then echo "would edit AGENTS.md (take out the ticket-to-pr block)"
    else cp "$gen/AGENTS.md" "$dest/AGENTS.md"; echo "edited    AGENTS.md (took out the ticket-to-pr block)"; fi
  elif grep -q '^## How to work a ticket' "$dest/AGENTS.md" 2>/dev/null; then
    echo "kept      AGENTS.md (an old ticket section with no markers: take it out by hand)"; kept=1
  fi
  # .gitignore: the kit's lines.
  if [ -f "$target/.gitignore" ]; then
    for line in "${IGNORED[@]}"; do
      grep -qxF "$line" "$target/.gitignore" || continue
      if [ "$check" = 1 ]; then echo "would drop .gitignore line $line"
      else grep -vxF "$line" "$target/.gitignore" > "$gen/gitignore" || true; cp "$gen/gitignore" "$target/.gitignore"; echo "dropped   .gitignore line $line"; fi
    done
    [ "$check" = 1 ] || [ -s "$target/.gitignore" ] || { rm -f "$target/.gitignore"; echo "removed   .gitignore (empty)"; }
  fi
  # The pre-push hook, when it is the one --hook added.
  hooks="$(git -C "$target" rev-parse --git-path hooks)"; case "$hooks" in /*) ;; *) hooks="$target/$hooks" ;; esac
  if grep -q 'Added by ticket-to-pr' "$hooks/pre-push" 2>/dev/null; then
    if [ "$check" = 1 ]; then echo "would remove the pre-push hook"; else rm -f "$hooks/pre-push"; echo "removed   pre-push hook"; fi
  fi
  # Folders the kit made, when they are empty now (rmdir removes nothing else).
  if [ "$check" = 0 ]; then
    for dir in .agents/skills/tdd .agents/skills/before-done .agents/skills .agents .claude/skills/tdd .claude/skills/before-done .claude/skills .claude .github/workflows .github scripts "$docs" backlog .ticket-to-pr; do
      ! inside "$dir" || rmdir "$dest/$dir" 2>/dev/null || true
    done
  fi
  # What is the repo's own and stays.
  for rel in .ticket-to-pr scripts/check-live.sh; do
    [ ! -e "$target/$rel" ] || echo "kept      $rel (your runner settings: remove by hand if you are done with them)"
  done
  if [ -d "$target/backlog" ]; then echo "kept      backlog/ (your tickets and plans)"; fi
  echo
  if [ "$check" = 1 ]; then echo "Nothing changed (--check)."
  else echo "Review with git status and git diff, then commit on a branch and open a PR."; fi
  [ "$kept" = 0 ] || echo "Some files stayed because they differ from the kit's copy: see 'kept' above."
  exit 0
fi

# The gate: the repo's make targets when it has them (the stack only picks the audit), else the
# kit's gate for the stack.
case "$make_arg" in
  auto) targets="$(make_targets "$target")" ;;
  none) targets="" ;;
  *) targets="$make_arg"
     case "$targets" in *[!A-Za-z0-9_./\ -]*|'') echo "--make takes make target names, or none" >&2; exit 2 ;; esac ;;
esac
if [ -n "$targets" ]; then
  [ -n "$stack" ] || stack="$(detect_stack 2>/dev/null)" || stack=""
else
  [ -n "$stack" ] || stack="$(detect_stack)"
fi
case "$stack" in go|python|node) ;; '') [ -n "$targets" ] || exit 2 ;; *) echo "--stack is go, python or node" >&2; exit 2 ;; esac
echo "stack     ${stack:-mixed or none (no dependency audit)}$([ "$local_only" = 1 ] && echo ' (local runner only)')"
if [ -n "$targets" ]; then
  echo "gate      make $targets, then the ${stack:-no} dependency audit"
  case " $targets " in *" check "*|*" lint "*) ;;
    *) echo "warning   no check or lint target, so this gate does not lint: add the repo's lint to MAKE_TARGETS, or --make none for the kit's gate" ;; esac
else echo "gate      the kit's $stack gate (stacks/$stack/check.sh)"; fi

skills_free
copy() {  # copy <relative path>
  local rel="$1" src="$tpl/$1" dst="$dest/$1"
  if [ "$rel" = scripts/check.sh ]; then  # the gate: the repo's make targets, or the kit's for the stack
    if [ -n "$targets" ]; then
      src="$gen/check.sh"; make_gate "$targets" "$stack" "$src"
    else src="$here/stacks/$stack/check.sh"; fi
  fi
  if [ -e "$dst" ]; then
    if [ "$rel" = scripts/check.sh ] && gate_state "$dst" "$stack" && [ "$G_STATE" = stale ]; then
      cp "$G_CUR" "$dst"; echo "updated   $rel (an unedited gate from kit $G_OLD: now the kit's, $G_NEW)"
    elif [ "$force" = 1 ] && [[ "$rel" == .github/workflows/* ]]; then
      cp "$src" "$dst"; echo "replaced  $rel"
    else
      echo "kept      $rel (exists)"
    fi
  else
    mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"; echo "added     $rel"
  fi
}

(cd "$tpl" && find . -type f ! -name AGENTS-ticket-section.md | sed 's#^\./##' | sort) | while read -r rel; do
  case "$rel" in
    .github/workflows/claude-review.yml) reviews claude || continue ;;  # the only reviewer with a workflow
    .github/*|.claude/settings.json) [ "$local_only" = 1 ] && continue ;;  # Actions only
    .ticket-to-pr/config) continue ;;  # the repo's own, beside a local kit: add_config
    .golangci.yml) [ "$stack" = go ] && [ -z "$targets" ] || continue   # a make gate lints the repo's own way
                   own="$(repo_lint_config)"
                   [ -z "$own" ] || { echo "kept      $own (the repo's own golangci-lint config: the gate uses it)"; continue; } ;;
  esac
  copy "$rel"
done
old_skills 0
link_skills
copy scripts/check.sh
chmod +x "$dest/scripts/check.sh"

if [ ! -f "$dest/AGENTS.md" ]; then
  printf '# AGENTS.md\n\nDescribe the repo, its layout and its commands here.\n' > "$dest/AGENTS.md"
  if [ "$kit_mode" = local ] && [ -f "$target/AGENTS.md" ]; then echo "added     AGENTS.md (the agent reads the repo's AGENTS.md, then this)"
  else echo "added     AGENTS.md (fill in the repo description)"; fi
fi
if grep -q 'ticket-to-pr:begin' "$dest/AGENTS.md"; then
  echo "kept      AGENTS.md ticket-to-pr block (exists; --update refreshes it)"
elif grep -q '^## How to work a ticket' "$dest/AGENTS.md"; then
  echo "kept      AGENTS.md ticket section (old, unmarked: replace it with template/AGENTS-ticket-section.md by hand)"
else
  cat "$tpl/AGENTS-ticket-section.md" >> "$dest/AGENTS.md"; echo "appended  AGENTS.md ticket section"
fi
# CLAUDE.md points Claude Code at AGENTS.md; other agents read AGENTS.md themselves. Added when
# Claude is in use: on Actions (the @claude workflow) or as a reviewer.
if [ -f "$dest/CLAUDE.md" ]; then :
elif [ "$local_only" = 0 ] || [ "$kit_mode" = local ] || reviews claude; then echo '@AGENTS.md' > "$dest/CLAUDE.md"; echo "added     CLAUDE.md"
else echo "skipped   CLAUDE.md (Claude not in use; if someone uses Claude Code here: echo @AGENTS.md > CLAUDE.md)"; fi

claude_reads
ignore_lines 0 || true
add_config 0 || true
[ "$local_only" = 0 ] || global_config

if [ "$hook" = 1 ] && [ "$kit_mode" = local ]; then
  echo "skipped   pre-push hook (a local kit has no gate in the repo: ticket-to-pr --gate-only runs it)"
elif [ "$hook" = 1 ]; then
  hooks="$(git -C "$target" rev-parse --git-path hooks)"
  case "$hooks" in /*) ;; *) hooks="$target/$hooks" ;; esac
  if [ -e "$hooks/pre-push" ]; then
    echo "kept      pre-push hook (exists; add ./scripts/check.sh to it yourself)"
  else
    mkdir -p "$hooks"
    cat > "$hooks/pre-push" <<'HOOK'
#!/bin/sh
# Added by ticket-to-pr: run the gate before every push. Skip once with: git push --no-verify
# With the runner installed the gate runs in its box, with the repo's services, as
# ticket-to-pr --gate-only does; without it, ./scripts/check.sh runs on this machine.
tp_a="$(git rev-parse --absolute-git-dir)" || exit 1
tp_t="$(git rev-parse --show-toplevel)" || exit 1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY
cd "$tp_t" || exit 1
tp_b="$(git rev-parse --absolute-git-dir)" || tp_b=
if ! [ "$tp_a" -ef "$tp_b" ]; then
  echo "REFUSED: GIT_DIR names $tp_a, which is not the repository of the folder judged (${tp_b:-git found none there, see its message above}). Push from a normal checkout, or run the checks by hand and push with --no-verify." >&2; exit 1
fi
# The gate judges the commit checked out. A push of another branch is not judged: say which, do not refuse.
# Nothing to read when run by hand in a terminal; a tag is compared by the commit it points to.
tp_h="$(git rev-parse HEAD 2>/dev/null)"
if [ ! -t 0 ]; then
  while read -r tp_ref tp_sha tp_rr tp_rs; do
    case "$tp_sha" in ''|*[!0]*) ;; *) continue ;; esac
    tp_c="$(git rev-parse -q --verify "$tp_sha^{commit}" 2>/dev/null)" || tp_c="$tp_sha"
    [ "$tp_c" = "$tp_h" ] || echo "NOT JUDGED: $tp_ref ($tp_sha) is pushed, but the gate judges the checked-out commit ($tp_h)." >&2
  done
fi
# With the runner, its gate fetches the default branch itself; a push has no remote to compare with: all is new.
if command -v ticket-to-pr >/dev/null 2>&1; then TP_PUSH=1; export TP_PUSH; exec ticket-to-pr --gate-only; fi
# No prompt nobody sees (a 401, an ssh password) and a time limit, by git's own settings; a person's own ssh command stays.
GIT_TERMINAL_PROMPT=0; export GIT_TERMINAL_PROMPT
if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "${GIT_SSH:-}" ] && [ -z "$(git config --get core.sshCommand)" ]; then GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3"; export GIT_SSH_COMMAND; fi
# The default branch, fetched by name (a single-branch clone or a refspec of the person's own would not bring it); origin is asked once.
tp_d="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)"; tp_d="${tp_d#origin/}"
if [ -z "$tp_d" ] || ! git rev-parse -q --verify "refs/remotes/origin/$tp_d" >/dev/null 2>&1; then
  tp_d="$(git -c http.lowSpeedLimit=1 -c http.lowSpeedTime=30 ls-remote --symref origin HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\(.*\)[[:space:]]HEAD$#\1#p' | head -1)"
fi
[ -z "$tp_d" ] || git -c http.lowSpeedLimit=1 -c http.lowSpeedTime=30 fetch -q origin "+refs/heads/$tp_d:refs/remotes/origin/$tp_d" 2>/dev/null || true
# The gate looks for origin/main unless told: name the branch the hook knows, unless the person has chosen.
if [ -z "${LINT_BASE:-}" ] && [ -n "$tp_d" ] && git rev-parse -q --verify "refs/remotes/origin/$tp_d" >/dev/null 2>&1; then LINT_BASE="refs/remotes/origin/$tp_d"; export LINT_BASE; fi
# Nothing uncommitted (new files included): this folder is what is pushed.
if [ -z "$tp_h" ] || [ -z "$(git status --porcelain --untracked-files=normal 2>&1)" ]; then exec ./scripts/check.sh; fi
# Else the commit is judged in a worktree of its own, removed after: a repair that is not committed would hide its failure.
if ! git cat-file -e "$tp_h:scripts/check.sh" 2>/dev/null; then
  echo "REFUSED: scripts/check.sh is not in the commit pushed ($tp_h). Commit it, or push with --no-verify." >&2; exit 1
fi
tp_w="$(mktemp -d "${TMPDIR:-/tmp}/tp-push.XXXXXX")" || exit 1
trap 'git worktree remove --force "$tp_w/repo" >/dev/null 2>&1; rm -rf "$tp_w"; git worktree prune' EXIT
trap 'exit 1' HUP INT TERM
git -c core.hooksPath=/dev/null worktree add -q --detach "$tp_w/repo" "$tp_h" >&2 || { echo "REFUSED: could not check out $tp_h to judge it. Commit or stash your changes, or push with --no-verify." >&2; exit 1; }
echo "Judging the commit $tp_h in a clean copy: uncommitted changes are not pushed."
(cd "$tp_w/repo" && ./scripts/check.sh) && exit 0
echo "The gate failed on the commit $tp_h, without your uncommitted changes and the files git ignores. Commit the fix; if it needs an ignored file, stash your changes and push again." >&2
exit 1
HOOK
    chmod +x "$hooks/pre-push"; echo "added     pre-push hook (runs the gate in the box with ticket-to-pr, else scripts/check.sh)"
  fi
fi

# Who reviews PRs: each reviewer reads the Code Review Rules in AGENTS.md (kit block).
echo; echo "reviewer  $review (rules: AGENTS.md, Code Review Rules)"
if reviews claude; then
  echo "  claude:  .github/workflows/claude-review.yml; needs the Claude GitHub App and the secret CLAUDE_CODE_OAUTH_TOKEN"
fi
if reviews copilot; then
  echo "  copilot: Settings > Rules > Rulesets > new branch ruleset on main > 'Automatically request"
  echo "           Copilot code review' and 'Review new pushes'. Copilot reads AGENTS.md itself."
fi
if reviews codex; then
  echo "  codex:   connect the repo to Codex (chatgpt.com/codex), then in Codex settings > Code review turn on"
  echo "           code review for the repo and Automatic review. One-off: comment '@codex review' on a PR."
fi

if [ "$kit_mode" = local ]; then
cat <<MSG

Local kit: in .ticket-to-pr/kit/, ignored by git (.git/info/exclude), never committed. Each
ticket's clone gets a copy; its PR carries only the change. Tickets go in backlog/ (also ignored):
mkdir -p backlog, then copy .ticket-to-pr/kit/backlog/TEMPLATE.md there.

Next, in this order:
  1. .ticket-to-pr/kit/scripts/check.sh: $(if [ -n "$targets" ]; then echo "it runs make $targets. Check those are the repo's full
     lint and unit tests (change MAKE_TARGETS if not)."; else echo "if the repo already has a full check (a CI job), make check.sh run
     that instead. See INSTALL.md."; fi)
  2. Optional: .ticket-to-pr/compose.yml for local services the tests need (no keys).
     Optional: your agent, model and reviewer in ~/.config/ticket-to-pr/config, or this repo's own
     in .ticket-to-pr/config (both all commented out; the repo's wins).
  3. Prove it: ticket-to-pr --gate-only, until it prints GATE PASSED; its TP-NOTE lines say what it
     did not judge (old failures, lint issue counts).
  4. .ticket-to-pr/kit/AGENTS.md: the agent reads the repo's own AGENTS.md (if any), then this one.
     Describe the repo there if the repo has no AGENTS.md of its own.
  5. Run tickets, from the repo: ticket-to-pr T-001   (and ticket-to-pr doctor, any time)
For agents you run by hand, a line for the repo's own AGENTS.md (the local kit does not touch it):
  The repo's skills are in .agents/skills/<name>/SKILL.md: read the one that fits before you start.
To share the kit with the team instead, reinstall with --commit and merge it (INSTALL.md).
MSG
exit 0
fi

if [ "$local_only" = 1 ]; then
cat <<MSG

Next, in this order:
  1. scripts/check.sh: $(if [ -n "$targets" ]; then echo "it runs make $targets. Check those are the repo's full lint and
     unit tests (change MAKE_TARGETS if not); targets that need Docker get services from step 2."; else echo "if the repo already has a full check (a CI job), make check.sh run that
     instead; else point the cd at the code. See INSTALL.md."; fi)
  2. Optional: .ticket-to-pr/compose.yml for local services the tests need (no keys).
     Optional: scripts/check-live.sh for tests that need keys, and .ticket-to-pr/secrets naming them.
     Optional: your agent, model and reviewer in ~/.config/ticket-to-pr/config, or this repo's own
     in .ticket-to-pr/config (both all commented out; the repo's wins).
  3. Prove it in the box: $here/local/run.sh --gate-only <repo>, until it prints GATE PASSED; its
     TP-NOTE lines say what it did not judge (old failures, lint issue counts).
  4. AGENTS.md: describe the repo, its layout and its conventions above the ticket section.
  5. Commit on a branch, open a PR, merge it.
  6. Run tickets, from the repo: ticket-to-pr T-001 (or $here/local/run.sh <repo> T-001; see $here/local/README.md)
MSG
exit 0
fi

cat <<'MSG'

Next, in this order:
  1. scripts/check.sh: make it the repo's real gate (INSTALL.md step 2). For Go, set COVERAGE_MIN
     to the current coverage. Run ./scripts/check.sh until it passes on main.
  2. AGENTS.md: describe the repo, its layout and its conventions above the ticket section.
  3. GitHub: turn Actions on; install the Claude GitHub App (https://github.com/apps/claude).
  4. Secrets (gh secret set NAME -R owner/repo, in your own terminal):
       CLAUDE_CODE_OAUTH_TOKEN  from `claude setup-token`
       TICKET_APP_PRIVATE_KEY   the publishing app's key, and the variable TICKET_APP_CLIENT_ID
                                (gh variable set): a GitHub App that mints a token per run (INSTALL.md step 6)
       CODEX_AUTH_JSON or OPENAI_API_KEY, only to run tickets with Codex
       COPILOT_GITHUB_TOKEN     only for Copilot: fine-grained, Copilot Requests only
  5. Branch protection on main: require a PR and the checks gate and secret-scan.
MSG
