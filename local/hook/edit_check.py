"""The edit check (TP_EDIT_CHECK): after an agent's edit or command, in its box, run the repo's own check and print
what is new since the base: edit_check.py <text|stderr|copilot>. local/lib/editcheck.sh mounts this folder read-only.

It advises: it never blocks, and whatever goes wrong here ends it in silence, for the gate runs the same check.
Beside it, from the runner: scripts/ as the base commit (or the local kit) has it, and session.json
{"session": name, "base": commit}. Its notes are in ~/.tp-edit-check: runs.tsv (session, outcome,
milliseconds, problems told), which the runner reads as information only, since the agent could write there.
"""
import collections
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.environ.get("TP_EDIT_WORK", "/work")
NOTES = os.path.expanduser("~/.tp-edit-check")
SCRIPT = "scripts/check-repo.sh"
LIMIT = float(os.environ.get("TP_EDIT_LIMIT", "10"))  # seconds one check may take
STRIKES = 2  # checks stopped or not run before it stays off for the session
MOST_LINES, MOST_BYTES = 20, 4000
INTRO = f"{SCRIPT}, this repo's own check, after your last change. Finish the change you are making, then fix each line:"


class Failed(Exception):
    """The check was stopped at its limit or could not run."""


def git(where, *args, **kw):
    cmd = ["git", "-C", where, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args]
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, check=True, **kw).stdout


def files():
    """{path: what would change with it} for each working file git tracks or would add."""
    found = {}
    for raw in git(WORK, "ls-files", "-z", "-co", "--exclude-standard").split(b"\0"):
        path = os.fsdecode(raw)
        if not path or path.startswith("scripts/"):
            continue
        try:
            st = os.lstat(os.path.join(WORK, path))
        except OSError:
            continue
        if not os.path.isdir(os.path.join(WORK, path)) or os.path.islink(os.path.join(WORK, path)):
            found[path] = [st.st_mtime_ns, st.st_size, st.st_mode]
    return found


def tree(where, base):
    """An empty checkout of <base> at <where>, with the repo's history and the saved scripts/."""
    shutil.rmtree(where, ignore_errors=True)
    os.makedirs(where)
    objects = git(WORK, "rev-parse", "--path-format=absolute", "--git-path", "objects").decode().strip()
    git(where, "init", "-q")
    with open(f"{where}/.git/objects/info/alternates", "w", encoding="utf-8") as f:
        f.write(objects + "\n")
    git(where, "update-ref", "--no-deref", "HEAD", base)
    git(where, "read-tree", base)


def scripts_in(where):
    shutil.rmtree(f"{where}/scripts", ignore_errors=True)
    shutil.copytree(f"{HERE}/scripts", f"{where}/scripts", symlinks=True)


def sync(where, now, had):
    """Bring <where> from the files it <had> to those of <now>, copying only what changed."""
    for path in had.keys() - now.keys():
        remove(f"{where}/{path}")
    for path, seen in now.items():
        if had.get(path) != seen:
            to = f"{where}/{path}"
            remove(to)
            parent = os.path.dirname(to)
            while parent != where and not os.path.isdir(parent):  # a file where a folder is now
                remove(parent)
                parent = os.path.dirname(parent)
            os.makedirs(os.path.dirname(to), exist_ok=True)
            shutil.copy2(f"{WORK}/{path}", to, follow_symlinks=False)


def remove(path):
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path, ignore_errors=True)
    elif os.path.lexists(path):
        os.remove(path)


def check(where):
    """The check's lines on <where>, none when it passes."""
    p = subprocess.Popen([f"./{SCRIPT}"], cwd=where, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        out = p.communicate(timeout=LIMIT)[0].decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        raise Failed("stopped") from None
    finally:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()
    if p.returncode in (126, 127) or p.returncode < 0:
        raise Failed("could not run")
    return [line.replace(where + "/", "").rstrip() for line in out.splitlines() if line.strip()] if p.returncode else []


def key(line):
    """A line as the gate compares it (new_issues in stacks/go/check.sh): without its line numbers."""
    return re.sub(r"line [0-9]+", "line N", re.sub(r":[0-9]+(:[0-9]+)?: ", ": ", line, count=1))


def base_lines(base):
    """What the check says of the base commit, worked out once a run."""
    kept = f"{NOTES}/base-{base}.json"
    if os.path.exists(kept):
        return load(kept)
    with tempfile.TemporaryDirectory(prefix="tp-edit-base-") as where:
        tree(where, base)
        git(where, "checkout-index", "-a", "-q")
        scripts_in(where)
        lines = check(where)
    save(kept, lines)
    return lines


def load(path, default=None):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def save(path, value):
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(value, f)
    os.replace(path + ".new", path)


def look(state, base):
    """Run the check on the working files as they are; the new problems the agent was not told of."""
    now = state["now"]
    where = f"{tempfile.gettempdir()}/tp-edit-tree"
    if not state["had"] or not os.path.isdir(where):
        tree(where, base)
        state["had"] = {}
        scripts_in(where)
    sync(where, now, state["had"])
    state["had"] = now
    git(where, "add", "-A")
    old = collections.Counter(key(line) for line in base_lines(base))
    told = collections.Counter(state["told"])
    new, still = [], []
    for line in check(where):
        k = key(line)
        if old[k] > 0:
            old[k] -= 1
            continue
        still.append(k)
        if told[k] > 0:
            told[k] -= 1
        else:
            new.append(line)
    state["told"] = still
    return new


def say(how, lines):
    text = ""
    for line in lines[:MOST_LINES]:
        if len(text) + len(line) > MOST_BYTES:
            break
        text += f"\n{line}"
    left = len(lines) - text.count("\n")
    text = INTRO + text + (f"\n({left} more: run ./scripts/check.sh)" if left else "")
    if how == "copilot":
        print(json.dumps({"additionalContext": text}))
    elif how == "stderr":
        print(text, file=sys.stderr)
        return 2  # how Claude and Codex hand a hook's words to the model after a tool ran
    else:
        print(text)
    return 0


def main(how):
    at = load(f"{HERE}/session.json")
    os.makedirs(NOTES, exist_ok=True)
    with open(f"{NOTES}/lock", "w", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)  # an agent's tools may run side by side
        kept = f"{NOTES}/{at['session']}.json"
        state = load(kept, {"seen": "", "had": {}, "told": [], "strikes": 0})
        if state["strikes"] >= STRIKES:
            return 0
        now = files()
        seen = hashlib.sha256(json.dumps(now, sort_keys=True).encode()).hexdigest()
        if seen == state["seen"] or not state["seen"] and not git(WORK, "status", "--porcelain"):
            return 0
        state.update(seen=seen, now=now, strikes=state["strikes"] + 1)
        save(kept, state)  # counted first: an agent that ends a slow hook ends this too
        start, new, outcome = time.monotonic(), [], "ran"
        try:
            new = look(state, at["base"])
            state["strikes"] -= 1
        except Failed as e:
            outcome = str(e)
        except (OSError, subprocess.CalledProcessError):
            outcome = "could not run"
            state["had"] = {}
        save(kept, state)
        with open(f"{NOTES}/runs.tsv", "a", encoding="utf-8") as f:
            f.write(f"{at['session']}\t{outcome}\t{int((time.monotonic() - start) * 1000)}\t{len(new)}\n")
    return say(how, new) if new else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1]))
    except Exception:  # noqa: BLE001  # the agent's work goes on whatever happens here; the gate decides
        sys.exit(0)
