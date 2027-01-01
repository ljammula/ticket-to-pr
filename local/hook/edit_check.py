"""The edit check (TP_EDIT_CHECK): after an agent's edit or command, in its box, run the repo's own check and print
what is new since the base: edit_check.py <text|stderr|copilot>. local/lib/editcheck.sh mounts this folder read-only.

It advises: it never blocks, and whatever goes wrong here ends it in silence, for the gate runs the same check.
Beside it, from the runner: scripts/ as the base commit (or the local kit) has it, and session.json
{"session": name, "base": commit, "kit": [a local kit's files]}. Its notes are in ~/.tp-edit-check: runs.tsv (session, outcome,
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
TEMP = os.environ.get("TP_EDIT_TEMP", "/tmp")  # not TMPDIR: a repo may set that to a folder in its own work tree
NOTES = os.path.expanduser("~/.tp-edit-check")
SCRIPT = "scripts/check-repo.sh"
LIMIT = float(os.environ.get("TP_EDIT_LIMIT", "10"))  # seconds one check may take
STRIKES = 2  # checks stopped or not run before it stays off for the session
TOTAL = float(os.environ.get("TP_EDIT_TOTAL", "180"))  # seconds all checks of a session may take, then it is off too
MOST_LINES, MOST_BYTES = 20, 4000
INTRO = f"{SCRIPT}, this repo's own check, after your last change. Finish the change you are making, then fix each line:"


class Failed(Exception):
    """The check was stopped at its limit or could not run."""


def git(where, *args, **kw):
    cmd = ["git", "--no-optional-locks", "-C", where, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args]
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, **({"stdin": subprocess.DEVNULL} if "input" not in kw else {}), **kw).stdout


def own(path, kit):
    """Whether a path is the runner's, not the change's: scripts/, its notes, a local kit's files."""
    return path == "scripts" or path.startswith("scripts/") or re.fullmatch(r"\.ticket[^/]*", path) is not None or path in kit


def files(kit):
    """{path: what would change with it} for each working file git tracks or would add."""
    found = {}
    straight = {}  # {folder: whether it is reached without a link}
    top = os.path.realpath(WORK)
    for raw in git(WORK, "ls-files", "-z", "-co", "--exclude-standard").split(b"\0"):
        path = os.fsdecode(raw)
        if not path or own(path, kit):
            continue
        folder = os.path.dirname(path)
        if folder not in straight:
            straight[folder] = os.path.realpath(os.path.join(top, folder)) == os.path.normpath(os.path.join(top, folder))
        full = os.path.join(WORK, path)
        try:
            st = os.lstat(full)
        except OSError:
            continue
        if straight[folder] and (os.path.islink(full) or not os.path.isdir(full)):
            found[path] = [st.st_mtime_ns, st.st_size, st.st_mode]
    return found


def changed(kit):
    """Whether the work folder differs from its commit in more than the runner's own files."""
    entries = git(WORK, "status", "--porcelain", "--no-renames", "-z").split(b"\0")
    return any(e and not own(os.fsdecode(e[3:]), kit) for e in entries)


def tree(where, base):
    """An empty checkout of <base> at <where>, with the repo's history."""
    shutil.rmtree(where, ignore_errors=True)
    os.makedirs(where)
    objects, shallow = (git(WORK, "rev-parse", "--path-format=absolute", "--git-path", name).decode().strip() for name in ("objects", "shallow"))
    git(where, "init", "-q", "--object-format=" + git(WORK, "rev-parse", "--show-object-format").decode().strip())
    with open(f"{where}/.git/objects/info/alternates", "w", encoding="utf-8") as f:
        f.write(objects + "\n")
    if os.path.exists(shallow):
        shutil.copy(shallow, f"{where}/.git/shallow")
    git(where, "update-ref", "--no-deref", "HEAD", base)
    git(where, "read-tree", base)


def put_back(where, base, at):
    """Undo what the last check wrote, changed or staged in <where>: its files are those of tree <at> again."""
    git(where, "update-ref", "--no-deref", "HEAD", base)
    git(where, "read-tree", "--reset", "-u", at)
    git(where, "clean", "-ffdxq")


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
            while parent != where and (os.path.islink(parent) or not os.path.isdir(parent)):  # a file where a folder is now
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
    # timeout: a check whose hook was killed ends by itself. The box has it; a Mac, where the tests run too, does not.
    ends = ["timeout", "-k", "1", str(LIMIT + 5)] if shutil.which("timeout") else []
    p = subprocess.Popen([*ends, f"./{SCRIPT}"], cwd=where, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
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
    if p.returncode and not out.strip() or p.returncode in (126, 127) or p.returncode < 0:  # the gate fails on these too
        raise Failed("could not run")
    return [line.replace(where + "/", "").replace(where, ".").rstrip() for line in out.splitlines() if line.strip()] if p.returncode else []


def key(line):
    """A line as the gate compares it (new_issues in stacks/go/check.sh): without its line numbers."""
    return re.sub(r"line [0-9]+", "line N", re.sub(r":[0-9]+(:[0-9]+)?: ", ": ", line, count=1))


def base_lines(base):
    """What the check says of the base commit, worked out once a run."""
    kept = f"{NOTES}/base-{base}.json"
    if os.path.exists(kept):
        return load(kept)
    with tempfile.TemporaryDirectory(prefix="tp-edit-base-", dir=TEMP) as where:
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


def look(state, base, kit):
    """Run the check on the working files as they are; the new problems the agent was not told of."""
    now = state["now"]
    where = f"{TEMP}/tp-edit-tree"
    if not state["had"] or not os.path.isdir(f"{where}/.git"):
        tree(where, base)
        state["had"] = {}
        held = {os.fsdecode(raw) for raw in git(where, "ls-files", "-z").split(b"\0")} & set(kit)
        git(where, "checkout-index", "-f", "-z", "--stdin", input="".join(f"{path}\0" for path in held).encode())
    else:
        put_back(where, base, state["tree"])
    sync(where, now, state["had"])
    scripts_in(where)  # each time: the agent can write to this copy
    state["had"] = now
    for entry in git(where, "ls-files", "-s", "-z").split(b"\0"):
        if entry.startswith(b"160000 "):  # a submodule: git add would drop one whose folder is missing
            os.makedirs(f"{where}/{os.fsdecode(entry.split(bytes([9]), 1)[1])}", exist_ok=True)
    git(where, "add", "-A", "-f", "--", ".", ":(exclude)scripts")  # scripts/ is the runner's: as the base commit tracks it
    state["tree"] = git(where, "write-tree").decode().strip()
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
        line = line if len(line) <= 1000 else line[:1000] + "..."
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


def stop(*_):
    raise Failed("stopped")


def main(how):
    at = load(f"{HERE}/session.json")
    kit = set(at.get("kit", ()))
    os.makedirs(NOTES, exist_ok=True)
    with open(f"{NOTES}/lock", "w", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)  # an agent's tools may run side by side
        kept = f"{NOTES}/{at['session']}.json"
        state = load(kept, {"seen": "", "had": {}, "told": [], "strikes": 0, "spent": 0})
        if state["strikes"] >= STRIKES or state["spent"] >= TOTAL:
            return 0
        now = files(kit)
        seen = hashlib.sha256(json.dumps(now, sort_keys=True).encode()).hexdigest()
        if seen == state["seen"] or not state["seen"] and not changed(kit):
            return 0
        state.update(seen=seen, now=now, strikes=state["strikes"] + 1)
        # Counted first, with the tree as unknown: an agent's CLI that kills a slow hook ends this too.
        save(kept, {**state, "had": {}, "now": {}})
        signal.signal(signal.SIGTERM, stop)
        start, new, outcome = time.monotonic(), [], "ran"
        try:
            new = look(state, at["base"], kit)
            state["strikes"] -= 1
        except Failed as e:
            outcome = str(e)
            state["had"] = {}
        except (OSError, subprocess.CalledProcessError):
            outcome = "could not run"
            state["had"] = {}
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        spent = time.monotonic() - start
        state.update(now={}, spent=state["spent"] + spent)
        save(kept, state)
        with open(f"{NOTES}/runs.tsv", "a", encoding="utf-8") as f:
            f.write(f"{at['session']}\t{outcome}\t{int(spent * 1000)}\t{len(new)}\n")
    return say(how, new) if new else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1]))
    except Exception:  # noqa: BLE001  # the agent's work goes on whatever happens here; the gate decides
        sys.exit(0)
