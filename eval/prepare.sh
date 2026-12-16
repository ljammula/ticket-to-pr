#!/usr/bin/env bash
# Turn one mined commit into an eval task folder:
#
#   eval/prepare.sh <task.json> <out-dir>
#
#   <out-dir>/repo/       the base tree as a single-commit repo (git archive: no later history to
#                         peek at), with the kit installed as a local kit (install.sh --local) and the
#                         ticket in backlog/<id>.md. The factory arm runs on this; the bare arm works
#                         in a plain clone of it (no kit).
#   <out-dir>/hidden/     NEVER shown to an agent: files/ (the commit's test files), hidden.patch
#                         (its test changes), gold.patch (its source changes), test_files.txt,
#                         deleted_tests.txt
#   <out-dir>/ticket.md   the backlog ticket (also in repo/backlog/)
#   <out-dir>/task.json   the task, as given
#
# task.json is a line from eval/mine.py plus the ticket, which a person writes from the gold diff
# as a user-facing issue (behaviour, public names the hidden tests call, acceptance criteria; no
# code, no test names): "id", "type" (feature|bug), "title", "ticket" (the markdown body: Context,
# Acceptance criteria, How we'll know it worked, Out of scope). Without "ticket" the task is built
# with a TODO ticket and this exits 3.
# Settings: EVAL_MAKE=auto|none|"<targets>" (install.sh --make; auto is what a stock install picks).
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"

task_json="${1:?usage: eval/prepare.sh <task.json> <out-dir>}"; out="${2:?usage: eval/prepare.sh <task.json> <out-dir>}"
j() { jq -r "$1 // empty" "$task_json"; }
src="$(j .clone)"; commit="$(j .commit)"; base="$(j .base)"
[ -d "$src/.git" ] || { echo "no clone at '$src' (the task's .clone)" >&2; exit 1; }
id="$(j .id)"; id="${id:-$(basename "$(j .repo)" .git)-${commit:0:8}}"
[ ! -e "$out/repo" ] || { echo "$out/repo exists: remove the task folder to rebuild it" >&2; exit 1; }
mkdir -p "$out/hidden/files"; out="$(cd "$out" && pwd)"
cp "$task_json" "$out/task.json"

# The test rule is the kit's own (guard.sh), so the eval and the guard agree on what a test is.
# shellcheck source=local/lib/guard.sh
. "$KIT/local/lib/guard.sh"

# 1. The base tree, alone: one commit, a fixed author and date, so two preparations are identical.
repo="$out/repo"; mkdir -p "$repo"
git -C "$src" archive "$base" | tar -x -C "$repo"
git -C "$repo" init -q -b main
git -C "$repo" add -A
GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z \
  git -C "$repo" -c user.name=eval -c user.email=eval@local commit -qm "base" --no-verify

# 2. Hidden material: the commit's test files and its two halves as patches.
git -C "$src" diff --name-only --diff-filter=d "$base" "$commit" | grep -E "$TEST_FILE" > "$out/hidden/test_files.txt" || true
git -C "$src" diff --name-only --diff-filter=D "$base" "$commit" | grep -E "$TEST_FILE" > "$out/hidden/deleted_tests.txt" || true
[ -s "$out/hidden/test_files.txt" ] || { echo "commit $commit changes no test file" >&2; exit 1; }
while IFS= read -r f; do
  mkdir -p "$out/hidden/files/$(dirname "$f")"; git -C "$src" show "$commit:$f" > "$out/hidden/files/$f"
done < "$out/hidden/test_files.txt"
tests=(); not_tests=()
while IFS= read -r f; do tests+=("$f"); not_tests+=(":!$f"); done < <(git -C "$src" diff --name-only "$base" "$commit" | grep -E "$TEST_FILE")
git -C "$src" diff --binary "$base" "$commit" -- "${tests[@]}" > "$out/hidden/hidden.patch"
git -C "$src" diff --binary "$base" "$commit" -- . "${not_tests[@]}" > "$out/hidden/gold.patch"

# 3. The kit, as a person would install it for the local runner: install.sh's own defaults for
# the gate (a Makefile's targets when the repo has them), no reviewer.
if [ -f "$repo/go.mod" ]; then stack=go; else stack=python; fi
"$KIT/install.sh" --local --stack "$stack" --review none --make "${EVAL_MAKE:-auto}" "$repo" > "$out/install.log"
grep -E '^(stack|gate) ' "$out/install.log" | sed 's/^/  /'

# 4. The ticket, in the repo's template format. plan: skip, so both arms start from the same text.
title="$(j .title)"; title="${title:-$(j .subject)}"
type="$(j .type)"; type="${type:-feature}"
body="$(j .ticket)"; missing=0
if [ -z "$body" ]; then missing=1
  body=$'## Context\nTODO: write this ticket from hidden/gold.patch as a user-facing issue.\n\n## Acceptance criteria\n- [ ] TODO\n'
fi
printf -- '---\nid: %s\ntitle: %s\ntype: %s\nstatus: ready\nplan: skip\n---\n\n%s\n' "$id" "$title" "$type" "$body" > "$out/ticket.md"
mkdir -p "$repo/backlog"; cp "$out/ticket.md" "$repo/backlog/$id.md"   # backlog/ is in .git/info/exclude

echo "task $id: $(wc -l < "$out/hidden/test_files.txt" | tr -d ' ') hidden test file(s), gold $(grep -c '^diff --git' "$out/hidden/gold.patch") file(s) -> $out"
[ "$missing" = 0 ] || { echo "no ticket in $task_json: write $out/ticket.md (and the task's .ticket) before using it" >&2; exit 3; }
