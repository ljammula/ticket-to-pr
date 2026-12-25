#!/usr/bin/env bash
# The bare arm's checkout: a plain clone of the task's base with the ticket inside it, and nothing
# that leads back to the task folder (no origin remote), so the agent needs no path near the
# hidden tests or the task's notes.
#
#   eval/bare.sh <task-dir> <dest>     <dest> must be outside <task-dir>; its git directory is <dest>.git
#
# The ticket goes in <dest>/.ticket.md and a helper in <dest>/.ticket-run (both excluded from git,
# and never scored). Give the agent only <dest>; it builds and tests with ./.ticket-run '<command>'
# (eval/boxrun.sh on <dest>: a box that mounts <dest> alone). Then score it with
#   EVAL_MODEL=<model> AGENT_SECONDS=<wall time> eval/score.sh <task-dir> <dest> bare
set -euo pipefail
task="$(cd "${1:?usage: eval/bare.sh <task-dir> <dest>}" && pwd)"; dest="${2:?usage: eval/bare.sh <task-dir> <dest>}"
for f in "$dest" "$dest.git"; do [ ! -e "$f" ] || { echo "$f exists" >&2; exit 1; }; done
mkdir -p "$(dirname "$dest")"; dest="$(cd "$(dirname "$dest")" && pwd)/$(basename "$dest")"
case "$dest/" in "$task"/*) echo "$dest is inside the task folder: put the arm elsewhere" >&2; exit 1 ;; esac
git clone -q --separate-git-dir="$dest.git" "$task/repo" "$dest"   # beside the folder, where no box reaches it
git -C "$dest" remote remove origin; rm -rf "$dest.git/logs"   # the reflog names the clone source
cp "$task/ticket.md" "$dest/.ticket.md"
# The agent's way to build and test: the box sees <dest> alone, never the kit or the hidden folder.
cat > "$dest/.ticket-run" <<EOF
#!/usr/bin/env bash
# Build or test in a box with this folder at /work: ./.ticket-run '<command>'
exec $(printf '%q' "$(cd "$(dirname "$0")" && pwd)/boxrun.sh") "\$(cd "\$(dirname "\$0")" && pwd)" "\$*"
EOF
chmod +x "$dest/.ticket-run"
printf '/.ticket.md\n/.ticket-run\n' >> "$dest.git/info/exclude"
echo "bare arm in $dest: the ticket is $dest/.ticket.md; build and test with ./.ticket-run '<command>'"
