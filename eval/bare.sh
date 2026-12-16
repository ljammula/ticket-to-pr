#!/usr/bin/env bash
# The bare arm's checkout: a plain clone of the task's base with the ticket inside it, and nothing
# that leads back to the task folder (no origin remote), so the agent needs no path near the
# hidden tests or the task's notes.
#
#   eval/bare.sh <task-dir> <dest>     <dest> must be outside <task-dir>
#
# The ticket goes in <dest>/.ticket.md (excluded from git, and never scored). Give the agent only
# <dest>; it builds and tests with eval/boxrun.sh <dest> '<command>'. Then score it with
#   EVAL_MODEL=<model> AGENT_SECONDS=<wall time> eval/score.sh <task-dir> <dest> bare
set -euo pipefail
task="$(cd "${1:?usage: eval/bare.sh <task-dir> <dest>}" && pwd)"; dest="${2:?usage: eval/bare.sh <task-dir> <dest>}"
[ ! -e "$dest" ] || { echo "$dest exists" >&2; exit 1; }
mkdir -p "$(dirname "$dest")"; dest="$(cd "$(dirname "$dest")" && pwd)/$(basename "$dest")"
case "$dest/" in "$task"/*) echo "$dest is inside the task folder: put the arm elsewhere" >&2; exit 1 ;; esac
git clone -q "$task/repo" "$dest"
git -C "$dest" remote remove origin; rm -rf "$dest/.git/logs"   # the reflog names the clone source
cp "$task/ticket.md" "$dest/.ticket.md"
echo /.ticket.md >> "$dest/.git/info/exclude"
echo "bare arm in $dest: the ticket is $dest/.ticket.md"
