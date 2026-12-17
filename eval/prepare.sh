#!/usr/bin/env bash
# Turn one mined commit into an eval task folder:
#
#   eval/prepare.sh <task.json> <out-dir>
#
#   <out-dir>/repo/       the base tree as a single-commit repo (git archive: no later history to
#                         peek at), with the kit installed as a local kit (install.sh --local) and the
#                         ticket in backlog/<id>.md. The factory arm runs on this; the bare arm works
#                         in a plain clone of it (no kit).
#   $EVAL_HIDDEN/<name of out-dir>/  NEVER shown to an agent, and kept out of the task folder so
#                         nothing an agent is pointed at sits beside it: files/ (the commit's tests,
#                         test helpers and test data: guard.sh's test_kind), hidden.patch (its
#                         changes to those), gold.patch (the rest), test_files.txt (the tests
#                         themselves), deleted_tests.txt (all three kinds), task.json (the task as given: its
#                         clone, commit, base, subject, files). EVAL_HIDDEN defaults to
#                         ~/.local/share/ticket-to-pr-eval/hidden; score.sh and validate.sh look there.
#   <out-dir>/ticket.md   the backlog ticket (also in repo/backlog/)
#   <out-dir>/task.json   id, type, title, ticket and base only: nothing that names the gold commit
#   Nothing derived from the hidden tests or the gold commit is ever written to <out-dir>: score.sh
#   and validate.sh write their scores, logs and counts to the hidden folder.
#
# task.json is a line from eval/mine.py plus the ticket, which a person writes from the gold diff
# as a user-facing issue (behaviour, public names the hidden tests call, acceptance criteria; no
# code, no test names): "id", "type" (feature|bug), "title", "ticket" (the markdown body: Context,
# Acceptance criteria, How we'll know it worked, Out of scope). Without "ticket" the task is built
# with a TODO ticket and this exits 3.
# Settings: EVAL_MAKE=auto|none|"<targets>" (install.sh --make; auto is what a stock install picks),
# EVAL_HIDDEN (above).
set -euo pipefail
EVAL="$(cd "$(dirname "$0")" && pwd)"; KIT="${EVAL%/eval}"

task_json="${1:?usage: eval/prepare.sh <task.json> <out-dir>}"; out="${2:?usage: eval/prepare.sh <task.json> <out-dir>}"
j() { jq -r "$1 // empty" "$task_json"; }
src="$(j .clone)"; commit="$(j .commit)"; base="$(j .base)"
[ -d "$src/.git" ] || { echo "no clone at '$src' (the task's .clone)" >&2; exit 1; }
id="$(j .id)"; id="${id:-$(basename "$(j .repo)" .git)-${commit:0:8}}"
[ ! -e "$out/repo" ] || { echo "$out/repo exists: remove the task folder to rebuild it" >&2; exit 1; }
mkdir -p "$out"; out="$(cd "$out" && pwd)"
hid="${EVAL_HIDDEN:-$HOME/.local/share/ticket-to-pr-eval/hidden}/$(basename "$out")"
[ ! -e "$hid" ] || { echo "$hid exists: remove it to rebuild the task" >&2; exit 1; }
mkdir -p "$hid/files"; chmod 700 "$hid"
# Clone, commit, base, subject and file list lead to the answer: they stay with the hidden tests.
cp "$task_json" "$hid/task.json"
jq '{id, type, title, ticket, base} | with_entries(select(.value != null))' "$task_json" > "$out/task.json"

# The test rule is the kit's own (guard.sh's test_kind), so the eval and the guard agree on what
# belongs to the tests: test files, their helpers (tests/__init__.py, a testutil package) and data.
# shellcheck source=local/lib/guard.sh
. "$KIT/local/lib/guard.sh"
# shellcheck source=eval/lib.sh
. "$EVAL/lib.sh"

# 1. The base tree, alone: one commit, a fixed author and date, so two preparations are identical.
repo="$out/repo"; mkdir -p "$repo"
git -C "$src" archive "$base" | tar -x -C "$repo"
git -C "$repo" init -q -b main
git -C "$repo" add -A
GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z \
  git -C "$repo" -c user.name=eval -c user.email=eval@local commit -qm "base" --no-verify

# 2. Hidden material, outside the task folder: what the commit changed in the tests, their helpers
# and their data (support in eval/lib.sh), and the rest as gold.patch. A helper is the tests': gold's
# goes with them, and scoring resets the arm's (a fix patched into tests/__init__.py is no fix).
kept="$(git -C "$src" diff --name-only --diff-filter=d "$base" "$commit" | support)"
while IFS= read -r f; do   # the tests themselves: what test_cmd runs
  [ -z "$f" ] || [ "$(test_kind "$f")" != test ] || echo "$f"; done <<<"$kept" > "$hid/test_files.txt"
git -C "$src" diff --name-only --diff-filter=D "$base" "$commit" | support > "$hid/deleted_tests.txt"
[ -s "$hid/test_files.txt" ] || { echo "commit $commit changes no test file" >&2; exit 1; }
while IFS= read -r f; do
  [ -n "$f" ] || continue; mkdir -p "$hid/files/$(dirname "$f")"; git -C "$src" show "$commit:$f" > "$hid/files/$f"
done <<<"$kept"
tests=(); not_tests=()
while IFS= read -r f; do tests+=(":(literal)$f"); not_tests+=(":(exclude,literal)$f"); done \
  < <(git -C "$src" diff --name-only "$base" "$commit" | support)
# A patch git apply takes, whatever the dev's git config (diff.external, color.ui=always, noprefix).
patch_of() { git -C "$src" diff --binary --no-ext-diff --no-color --no-textconv --src-prefix=a/ --dst-prefix=b/ "$base" "$commit" -- "$@"; }
patch_of "${tests[@]}" > "$hid/hidden.patch"
patch_of . "${not_tests[@]}" > "$hid/gold.patch"

# 3. The kit, as a person would install it for the local runner: install.sh's own defaults for
# the gate (a Makefile's targets when the repo has them), no reviewer.
if [ -f "$repo/go.mod" ]; then stack=go
elif [ -f "$repo/package.json" ] && [ ! -f "$repo/pyproject.toml" ] && [ ! -f "$repo/setup.py" ]; then stack=node
else stack=python; fi
"$KIT/install.sh" --local --stack "$stack" --review none --make "${EVAL_MAKE:-auto}" "$repo" > "$out/install.log"
grep -E '^(stack|gate) ' "$out/install.log" | sed 's/^/  /'

# 4. The ticket, in the repo's template format. plan: skip, so both arms start from the same text.
title="$(j .title)"; title="${title:-$(j .subject)}"
type="$(j .type)"; type="${type:-feature}"
body="$(j .ticket)"; missing=0
if [ -z "$body" ]; then missing=1
  body=$'## Context\nTODO: write this ticket from the hidden gold.patch as a user-facing issue.\n\n## Acceptance criteria\n- [ ] TODO\n'
fi
printf -- '---\nid: %s\ntitle: %s\ntype: %s\nstatus: ready\nplan: skip\n---\n\n%s\n' "$id" "$title" "$type" "$body" > "$out/ticket.md"
mkdir -p "$repo/backlog"; cp "$out/ticket.md" "$repo/backlog/$id.md"   # backlog/ is in .git/info/exclude

echo "task $id: $(wc -l < "$hid/test_files.txt" | tr -d ' ') hidden test file(s), gold $(grep -c '^diff --git' "$hid/gold.patch") file(s) -> $out (hidden tests: $hid)"
[ "$missing" = 0 ] || { echo "no ticket in $task_json: write $out/ticket.md (and the task's .ticket) before using it" >&2; exit 3; }
