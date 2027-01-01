#!/usr/bin/env bash
# The local kit: the kit's files kept in the repo's .ticket-to-pr/kit/ (listed in .git/info/exclude,
# never committed) instead of committed to the repo. Each run copies them into its clone, keeps
# them out of the commit, and copies them again before the gate, so an agent cannot weaken it.
# Sourced by run.sh, never run.

LOCAL_KIT=.ticket-to-pr/kit
# Scratch files the runner makes in a clone. A committed kit lists them in .gitignore; a local
# kit lists them in the clone's .git/info/exclude.
SCRATCH=(.ticket-summary.md .ticket-gate.log .ticket.md coverage.out .ticket-to-pr/plans/ backlog/plans/ .ticket-prompt.md .ticket-done)
# The repo's runner settings: committed with a committed kit, else this checkout's copy.
SETTINGS=(.ticket-to-pr/compose.yml .ticket-to-pr/plan-paths .ticket-to-pr/allow-hosts .ticket-to-pr/env)
# The kit files a gate needs (the rest, AGENTS.md, skills, the ticket template, the standards, are
# for the agent): a repo-wide check such as prettier would judge them as the change's files.
GATE_KIT='^(scripts/|\.golangci\.)'

kit_dir() { [ -d "$1/$LOCAL_KIT" ] && printf '%s' "$1/$LOCAL_KIT"; }  # kit_dir <repo>: the local kit, or nothing

# kit_missing <kit dir>: one line per kit file the local kit lacks; scripts/check.sh must be executable.
kit_missing() {
  local f
  [ -x "$1/scripts/check.sh" ] || echo "scripts/check.sh$([ -e "$1/scripts/check.sh" ] && echo ' (not executable)')"
  for f in $KIT_FILES; do [ -f "$1/$f" ] || echo "$f"; done
  for f in $KIT_SKILLS; do [ -f "$1/.agents/skills/$f/SKILL.md" ] || [ -f "$1/.claude/skills/$f/SKILL.md" ] || echo ".claude/skills/$f/SKILL.md"; done
}

kit_list() { (cd "$1" && find . -type f | sed 's#^\./##' | sort); }  # kit_list <kit dir>

# tracked <work> <base> <path>: the path is in the base commit.
tracked() { git -C "$1" cat-file -e "$2:$3" 2>/dev/null; }

# base_agents <work> <base>: the repo's AGENTS.md text at <base>, following a symlink in the repo
# (AGENTS.md -> CLAUDE.md) one step, and only to a path inside it.
base_agents() {
  local mode target
  mode="$(git -C "$1" ls-tree "$2" -- AGENTS.md | awk '{print $1}')"
  if [ "$mode" = 120000 ]; then
    target="$(git -C "$1" cat-file blob "$2:AGENTS.md")"
    case "/$target/" in /*/../*|//*) return 0 ;; esac   # outside the repo: no text
    git -C "$1" show "$2:${target#./}" 2>/dev/null || true
  else git -C "$1" show "$2:AGENTS.md"; fi
}

# clear_path <work> <rel>: make <work>/<rel> safe to write from the host. The agent had the work
# tree: a symlink there (the file, or a folder on its way) would send the write out of it. Each
# one goes, as does anything that is not a folder where a folder must be, and the file itself.
clear_path() {
  local p="$1" part rest="$2"
  while [ "${rest#*/}" != "$rest" ]; do
    part="${rest%%/*}"; rest="${rest#*/}"; p="$p/$part"
    if [ -L "$p" ] || { [ -e "$p" ] && [ ! -d "$p" ]; }; then rm -rf "$p"; fi
  done
  rm -rf "${p:?}/${rest:?}"
  mkdir -p "$p"
}

# add_ex <file> <line>: the line in that exclude list, once.
add_ex() { grep -qxF -- "$2" "$1" 2>/dev/null || printf '%s\n' "$2" >> "$1"; }

# no_compiled <work>: Python's compiled files into the clone's exclude list, so running the tests
# never puts them in a commit, whatever the repo's .gitignore says or lacks. Those it tracks stay
# tracked. The guard refuses any other way in (COMPILED_PY in local/lib/guard.sh).
no_compiled() {
  local ex p
  ex="$(git -C "$1" rev-parse --git-path info/exclude)" || return 1
  case "$ex" in /*) ;; *) ex="$1/$ex" ;; esac
  mkdir -p "$(dirname "$ex")" || return 1
  for p in __pycache__/ '*.py[cod]'; do add_ex "$ex" "$p"; done
}

# sweep_compiled <work>: delete the untracked ones a repo's own .gitignore lets back in (one that
# ignores all but what it lists): git add -A would take them.
sweep_compiled() { git -C "$1" clean -fdq -- ':(icase)*.py[cod]' ':(icase,glob)**/__pycache__/**'; }

# drop_compiled <work> <base>: Python's compiled files <base> does not have out of the index, where a
# PR an older kit built, or the agent's own git add -f, put them, and off the disk where git would add them again.
drop_compiled() {
  local f
  git -C "$1" ls-files -z -- ':(icase)*.py[cod]' ':(icase,glob)**/__pycache__/**' | while IFS= read -r -d '' f; do
    git -C "$1" cat-file -e "$2:$f" 2>/dev/null || printf '%s\0' "$f"
  done | git -C "$1" update-index -z --force-remove --stdin
  sweep_compiled "$1"
}

# kit_to <work> <base> <kit file>: where that file goes in the clone. A skill goes to .agents/skills, from
# a kit that still has it in .claude/skills too; to .claude/skills where the repo's .agents/skills is a
# link. So a link between the two stays, and the agent still finds the repo's own skills through it.
kit_to() {
  local home
  case "$3" in
    .agents/skills/*|.claude/skills/*)
      for home in .agents .claude; do
        git -C "$1" ls-tree "$2" -- "$home" "$home/skills" | grep '^120000 ' >/dev/null || { printf '%s\n' "$home/skills/${3#.*/skills/}"; return 0; }
      done ;;
  esac
  printf '%s\n' "$3"
}

# kit_in <kit> <repo> <work> <base> [gate]: put the kit into a clone, fresh, over anything there.
# AGENTS.md: the repo's own (from <base>), then the kit's. A CLAUDE.md the repo has is kept.
# What the repo does not track goes into the clone's exclude list, so git add never stages it.
# With "gate": only the files the gate needs (GATE_KIT), and no settings: the gate's checkout is the
# commit's tree plus its gate, nothing an agent reads.
kit_in() {
  local kit="$1" repo="$2" work="$3" base="$4" only="${5:-}" rel ex
  ex="$(git -C "$work" rev-parse --git-path info/exclude)"; case "$ex" in /*) ;; *) ex="$work/$ex" ;; esac
  local to
  mkdir -p "$(dirname "$ex")"; touch "$ex"
  for rel in "${SCRATCH[@]}"; do add_ex "$ex" "/$rel"; done
  while IFS= read -r rel; do
    [ -z "$only" ] || printf '%s\n' "$rel" | grep -qE "$GATE_KIT" || continue
    if [ "$rel" = AGENTS.md ] && tracked "$work" "$base" AGENTS.md; then
      clear_path "$work" AGENTS.md
      { base_agents "$work" "$base"; echo; grep -v -e '^# AGENTS\.md$' -e '^Describe the repo, its layout and its commands here\.$' "$kit/AGENTS.md"; } > "$work/AGENTS.md"
      continue
    fi
    [ "$rel" != CLAUDE.md ] || ! tracked "$work" "$base" CLAUDE.md || continue
    # The repo's own lint settings win over the kit's (any name golangci-lint reads).
    case "$rel" in .golangci.*) ! git -C "$work" ls-tree --name-only "$base" | grep '^\.golangci\.' >/dev/null || continue ;; esac
    to="$(kit_to "$work" "$base" "$rel")"
    clear_path "$work" "$to"; cp -p "$kit/$rel" "$work/$to"
    tracked "$work" "$base" "$to" || add_ex "$ex" "/$to"
  done < <(kit_list "$kit")
  [ -z "$only" ] || return 0
  for rel in "${SETTINGS[@]}"; do
    tracked "$work" "$base" "$rel" || [ -L "$repo/$rel" ] || [ ! -f "$repo/$rel" ] || { clear_path "$work" "$rel"; cp "$repo/$rel" "$work/$rel"; add_ex "$ex" "/$rel"; }
  done
}

# kit_out <kit> <work> <base>: what the repo tracks back as <base> has it, before the guard reads
# the change: kit files the repo tracks, and folders on their way that the repo tracks as symlinks
# (.claude -> .agents), which kit_in replaced with real folders. (Untracked kit files are excluded;
# kit_in rewrites them before the gate.) Fails, touching nothing more, when a folder on a kit path is
# a link the base does not have: the agent planted it, and an rm or a checkout through it would act
# on whatever it points to (a folder of this Mac's).
kit_out() {
  local rel p part rest
  while IFS= read -r rel; do
    rel="$(kit_to "$2" "$3" "$rel")"; p=""; rest="$rel"
    while [ "${rest#*/}" != "$rest" ]; do
      part="${rest%%/*}"; rest="${rest#*/}"; p="${p:+$p/}$part"
      if [ "$(git -C "$2" ls-tree "$3" -- "$p" | awk '{print $1}')" = 120000 ]; then
        rm -rf "${2:?}/$p"; git -C "$2" checkout -q "$3" -- "$p"; break   # folders above it: checked already
      fi
      if [ -L "$2/$p" ]; then say "the agent replaced the folder $p with a link: the run stops (nothing followed)"; return 1; fi
    done
    if tracked "$2" "$3" "$rel"; then git -C "$2" checkout -q "$3" -- "$rel"; fi
  done < <(kit_list "$1")
}

# kit_copy <kit> <dir>: the kit's gate (GATE_KIT) into a plain copy of the checkout (the gate-only
# run): the repo as it is, plus its gate, never the agent's files (AGENTS.md, skills, templates).
kit_copy() {
  local rel
  while IFS= read -r rel; do
    printf '%s\n' "$rel" | grep -qE "$GATE_KIT" || continue
    clear_path "$2" "$rel"; cp -p "$1/$rel" "$2/$rel"
  done < <(kit_list "$1")
}
