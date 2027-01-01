"""Keep what is usable of the explorer's note: explore.py <repo> <base commit> < note. local/lib/explore.sh runs it.

One line each, "<path>: <why>" with a path the base commit holds, or "searched: <what, and that it led nowhere>".
Anything else goes: the note is hints from an agent, and the builder follows each path. Prints the kept lines and
ends with exit 1 when there are none.
"""
import posixpath
import re
import subprocess
import sys

LINES, BYTES = 60, 6000


def paths(repo, base):
    """Every file and folder of the commit."""
    out = subprocess.run(["git", "-C", repo, "ls-tree", "-r", "-t", "-z", "--name-only", base], stdout=subprocess.PIPE, check=True).stdout
    return {p for p in out.decode("utf-8", "surrogateescape").split("\0") if p}


def keep(line, known):
    """The line as the builder gets it, or None."""
    line = " ".join("".join(c if c.isprintable() else " " for c in line).split())
    line = re.sub(r"^[-*] ", "", line)
    if re.match(r"searched: \S", line, re.I):
        return line
    at = line.find(": ")
    while at > 0:  # a path may hold ": " itself
        path = re.sub(r":\d+(-\d+)?$", "", line[:at].strip("`"))
        if posixpath.normpath(path) in known:
            return f"{line[:at].strip('`')}: {line[at + 2:]}"
        at = line.find(": ", at + 1)
    return None


def main(repo, base):
    known = paths(repo, base)
    text = ""
    seen = set()
    for raw in sys.stdin.buffer.read(1_000_000).decode("utf-8", "replace").splitlines():
        line = keep(raw, known)
        if line is None or line in seen:
            continue
        if len(seen) == LINES or len((text + line).encode()) >= BYTES:
            break
        seen.add(line)
        text += line + "\n"
    sys.stdout.buffer.write(text.encode("utf-8", "replace"))
    return 0 if text else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
