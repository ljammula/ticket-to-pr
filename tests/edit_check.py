#!/usr/bin/env python3
"""Offline tests of the edit check (local/hook/edit_check.py), on throwaway repos: python3 tests/edit_check.py"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
TMP = tempfile.TemporaryDirectory()
fails = 0
GREP = """#!/usr/bin/env bash
cd "$(dirname "$0")/.." || exit 1
! git grep -n bad -- '*.txt' | sed -E 's/^([^:]*:[0-9]+:).*/\\1 write good/' | grep .
"""


def check(name, got, want):
    global fails
    fails += got != want
    print(("ok   " if got == want else "FAIL ") + name + ("" if got == want else f"\n  want {want!r}\n  got  {got!r}"))


class Repo:
    """A repo at a base commit, and the hook folder the runner would mount for it."""

    def __init__(self, script=GREP, files=None, limit="10"):
        self.dir = tempfile.mkdtemp(dir=TMP.name)
        for name in ("work", "hook/scripts", "home", "tmp"):
            os.makedirs(f"{self.dir}/{name}")
        self.env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull, "HOME": f"{self.dir}/home",
                    "TMPDIR": f"{self.dir}/tmp", "TP_EDIT_WORK": f"{self.dir}/work", "TP_EDIT_LIMIT": limit}
        self.git("init", "-q")
        for path, text in {"old.txt": "bad old\n", "ok.txt": "fine\n", ".gitignore": "ignored/\n", **(files or {})}.items():
            self.write(path, text)
        for where in (f"{self.dir}/work/scripts", f"{self.dir}/hook/scripts"):
            os.makedirs(where, exist_ok=True)
            with open(f"{where}/check-repo.sh", "w", encoding="utf-8") as f:
                f.write(script)
            os.chmod(f"{where}/check-repo.sh", 0o755)
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "base")
        self.base = self.git("rev-parse", "HEAD").strip()
        shutil.copy(f"{ROOT}/local/hook/edit_check.py", f"{self.dir}/hook/")
        self.session("agent-1")

    def git(self, *args):
        return subprocess.run(["git", "-C", f"{self.dir}/work", *args], check=True, env=self.env, stdout=subprocess.PIPE, text=True).stdout

    def session(self, name):
        with open(f"{self.dir}/hook/session.json", "w", encoding="utf-8") as f:
            json.dump({"session": name, "base": self.base}, f)

    def write(self, path, text):
        os.makedirs(os.path.dirname(f"{self.dir}/work/{path}"), exist_ok=True)
        with open(f"{self.dir}/work/{path}", "w", encoding="utf-8") as f:
            f.write(text)

    def hook(self, how="text"):
        p = subprocess.run([sys.executable, f"{self.dir}/hook/edit_check.py", how], env=self.env, capture_output=True, text=True, input="{}", check=False)
        self.code, self.err = p.returncode, p.stderr
        return p.stdout

    def said(self):
        """The problems it told of, without its first line."""
        return self.hook().splitlines()[1:]

    def runs(self):
        try:
            with open(f"{self.dir}/home/.tp-edit-check/runs.tsv", encoding="utf-8") as f:
                return [(a[1], a[3]) for a in (line.rstrip("\n").split("\t") for line in f)]
        except OSError:
            return []


def telling():
    r = Repo()
    check("nothing changed yet: nothing said, nothing run", (r.said(), r.runs()), ([], []))
    r.write("new.txt", "bad\n")
    check("a new problem is told, the base's is not", r.said(), ["new.txt:1: write good"])
    check("no change since: the check does not run again", (r.said(), len(r.runs())), ([], 1))
    r.write("new.txt", "one\nbad\n")
    check("the same problem on another line is not told twice", r.said(), [])
    r.write("old.txt", "x\nbad old\n")
    check("the base's problem on another line is not told", r.said(), [])
    r.write("old.txt", "bad old\nbad again\n")
    check("a second problem like the base's in one file is", r.said(), ["old.txt:2: write good"])
    r.write("new.txt", "fine\n")
    check("fixed: silence", r.said(), [])
    r.write("new.txt", "bad\n")
    check("a problem that comes back is told again", r.said(), ["new.txt:1: write good"])
    os.remove(f"{r.dir}/work/new.txt")
    r.write("new.txt/in.txt", "bad\n")
    check("a folder where a file was", r.said(), ["new.txt/in.txt:1: write good"])
    r.write("ignored/a.txt", "bad\n")
    check("an ignored file is not looked at", r.said(), [])
    r.session("agent-2")
    check("a retry is a session of its own: what is still wrong is told once more", sorted(r.said()), ["new.txt/in.txt:1: write good", "old.txt:2: write good"])


def ways():
    r = Repo()
    r.write("new.txt", "bad\n")
    check("stderr: nothing on stdout, exit 2, the words on stderr", (r.hook("stderr"), r.code, "new.txt:1: write good" in r.err), ("", 2, True))
    r.write("two.txt", "bad\n")
    check("copilot: JSON with additionalContext", "two.txt:1: write good" in json.loads(r.hook("copilot"))["additionalContext"], True)
    many = Repo()
    for n in range(30):
        many.write(f"n{n:02}.txt", "bad\n")
    lines = many.said()
    check("a long list is cut and says how much is left", (len(lines), lines[-1]), (21, "(10 more: run ./scripts/check.sh)"))


def untouched():
    r = Repo()
    r.write("scripts/check-repo.sh", "#!/bin/sh\nexit 0\n")
    r.write("new.txt", "bad\n")
    before = r.git("status", "--porcelain"), sorted(os.listdir(f"{r.dir}/work/.git"))
    check("the clone's own copy of the script, changed by the agent, is not what runs", r.said(), ["new.txt:1: write good"])
    check("the clone and its index are as they were", (r.git("status", "--porcelain"), sorted(os.listdir(f"{r.dir}/work/.git"))), before)
    w = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\necho junk > made.txt; rm -f ok.txt; echo \"$PWD/a.txt:1: full path\"; exit 1\n")
    w.write("new.txt", "x\n")
    w.said()
    check("what the script writes or removes stays out of the clone", (os.path.exists(f"{w.dir}/work/made.txt"), os.path.exists(f"{w.dir}/work/ok.txt")), (False, True))


def broken():
    slow = Repo("#!/usr/bin/env bash\ngrep -q slow \"$(dirname \"$0\")/../ok.txt\" || exit 0\nsleep 30 & sleep 30\n", limit="0.5")
    start = time.monotonic()
    for n in range(3):
        slow.write("ok.txt", f"slow {n}\n")
        check(f"slow, change {n + 1}: silence", (slow.said(), slow.code), ([], 0))
    check("slow: stopped at its limit, and off for the session after two", slow.runs(), [("stopped", "0")] * 2)
    check("slow: it took about its limit, twice", time.monotonic() - start < 10, True)
    slow.session("agent-2")
    slow.write("ok.txt", "fine again\n")
    slow.said()
    check("slow: the next session starts afresh", slow.runs()[-1], ("ran", "0"))
    none = Repo("#!/no/such/shell\n")
    none.write("a.txt", "bad\n")
    check("a script that can't start: silence, and recorded", (none.said(), none.code, none.runs()), ([], 0, [("could not run", "0")]))
    lost = Repo()
    lost.write("a.txt", "bad\n")
    os.remove(f"{lost.dir}/hook/session.json")
    check("no session file: silence", (lost.hook("stderr"), lost.err, lost.code), ("", "", 0))


for test in (telling, ways, untouched, broken):
    test()
print(f"{fails} failed")
sys.exit(1 if fails else 0)
