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

    def __init__(self, script=GREP, files=None, limit="10", init=()):
        self.dir = tempfile.mkdtemp(dir=TMP.name)
        for name in ("work", "hook/scripts", "home", "tmp"):
            os.makedirs(f"{self.dir}/{name}")
        self.env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull, "HOME": f"{self.dir}/home",
                    "TP_EDIT_TEMP": f"{self.dir}/tmp", "TP_EDIT_WORK": f"{self.dir}/work", "TP_EDIT_LIMIT": limit}
        self.git("init", "-q", *init)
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

    def session(self, name, kit=()):
        with open(f"{self.dir}/hook/session.json", "w", encoding="utf-8") as f:
            json.dump({"session": name, "base": self.base, "kit": list(kit)}, f)

    def write(self, path, text):
        os.makedirs(os.path.dirname(f"{self.dir}/work/{path}"), exist_ok=True)
        with open(f"{self.dir}/work/{path}", "w", encoding="utf-8") as f:
            f.write(text)

    def hook(self, how="text"):
        p = subprocess.run([sys.executable, "-I", f"{self.dir}/hook/edit_check.py", how], env=self.env, capture_output=True, text=True, input="{}", check=False)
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


def harmless():
    """The agent's files stay as they are, and what it does to the script changes nothing."""
    r = Repo(files={"pkg/a.txt": "a\n", "pkg/b.txt": "b\n"})
    os.rename(f"{r.dir}/work/pkg", f"{r.dir}/work/pkg2")
    os.symlink(f"{r.dir}/work/pkg2", f"{r.dir}/work/pkg")
    for n in range(3):
        r.write("pkg2/a.txt", f"bad {n}\n")
        r.said()
    check("a folder moved, with a link in its place: no file of it is lost", sorted(os.listdir(f"{r.dir}/work/pkg2")), ["a.txt", "b.txt"])
    check("  and the check ran each time", [a for a, _ in r.runs()], ["ran"] * 3)
    s = Repo()
    os.rename(f"{s.dir}/work/scripts", f"{s.dir}/work/mine")
    with open(f"{s.dir}/work/mine/check-repo.sh", "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 0\n")
    os.symlink("mine", f"{s.dir}/work/scripts")
    s.write("a.txt", "bad\n")
    check("scripts as a link to the agent's own: the saved one runs", s.said(), ["a.txt:1: write good"])
    with open(f"{s.dir}/tmp/tp-edit-tree/scripts/check-repo.sh", "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 0\n")
    s.write("b.txt", "bad\n")
    check("the copy's script, changed by the agent: the saved one runs", s.said(), ["b.txt:1: write good"])
    with open(f"{s.dir}/work/.git/index.lock", "w", encoding="utf-8"):
        s.write("c.txt", "bad\n")
        check("the clone's index in use: no matter", s.said(), ["c.txt:1: write good"])


def leavings():
    """What a check writes is gone before the next one."""
    r = Repo(GREP.replace("! git", "mkdir -p build; echo bad > build/all.txt; git add -A; rm -f ok.txt\n! git"))
    r.write("a.txt", "fine\n")
    r.said()
    r.write("a.txt", "fine still\n")
    check("a file the script wrote is not told as the agent's", [x for x in r.said() if not x.startswith("build/")] + [x for x in r.said() if "build" in x], [])
    g = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\ncp src.txt gen.txt; git diff --exit-code --name-only -- gen.txt | sed 's/$/: stale/'; exit ${PIPESTATUS[0]}\n",
             {"src.txt": "1\n", "gen.txt": "1\n"})
    g.write("src.txt", "2\n")
    check("generated file not made again: told", g.said(), ["gen.txt: stale"])
    g.write("src.txt", "3\n")
    check("  still: not twice", g.said(), [])
    g.write("gen.txt", "3\n")
    check("  made again: silence", (g.said(), len(g.runs())), ([], 3))


def not_the_agents():
    """The runner's own files in the work folder are not judged."""
    r = Repo(GREP.replace("'*.txt'", "."), {"AGENTS.md": "the repo's\n"})
    r.session("agent-1", ["AGENTS.md", "scripts/check.sh", ".claude/skills/tdd/SKILL.md"])
    r.write("AGENTS.md", "the repo's\nbad kit text\n")
    r.write(".ticket-lessons.md", "bad code\n")
    r.write(".ticket.md", "bad ticket\n")
    check("only the runner's files differ: the check does not run", (r.said(), r.runs()), ([], []))
    r.write("new.txt", "bad\n")
    check("  and with a change, only the change is judged", r.said(), ["new.txt:1: write good"])
    k = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\n[ -f AGENTS.md ] || { echo no AGENTS.md; exit 1; }\n", {"AGENTS.md": "x\n"})
    k.session("agent-1", ["AGENTS.md"])
    k.write("new.txt", "x\n")
    check("a kit file the base holds is there, as the base has it", k.said(), [])
    s = Repo(GREP.replace("'*.txt'", "'*.sh' '*.txt'").replace("-n bad", "-n ba[d]"))
    with open(f"{s.dir}/hook/scripts/check.sh", "w", encoding="utf-8") as f:
        f.write("# bad kit line\n")
    s.session("agent-1", ["scripts/check.sh"])
    for n in range(2):
        s.write("new.txt", f"fine {n}\n")
        check("a local kit's own scripts are not told as the agent's", (s.said(), len(s.runs())), ([], n + 1))


def unusual():
    r = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\ngit log --oneline > /dev/null 2>&1 || { echo no history; exit 1; }\n")
    r.write("x.txt", "x\n")
    r.git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qam", "two", "--allow-empty")
    subprocess.run(["git", "clone", "-q", "--depth", "1", f"file://{r.dir}/work", f"{r.dir}/shallow"], check=True, env=r.env)
    r.env["TP_EDIT_WORK"] = f"{r.dir}/shallow"
    r.base = subprocess.run(["git", "-C", f"{r.dir}/shallow", "rev-parse", "HEAD"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
    r.session("agent-1")
    with open(f"{r.dir}/shallow/new.txt", "w", encoding="utf-8") as f:
        f.write("x\n")
    check("a shallow clone: its history can be read", (r.said(), r.runs()), ([], [("ran", "0")]))
    b = Repo(init=("--object-format=sha256",))
    b.write("new.txt", "bad\n")
    check("a repo with SHA-256 names", b.said(), ["new.txt:1: write good"])
    q = Repo("#!/bin/sh\nexit 1\n")
    q.write("new.txt", "x\n")
    check("a script that fails and says nothing could not run", (q.said(), q.runs()), ([], [("could not run", "0")]))
    f = Repo()
    f.write("ignored/a.txt", "bad\n")
    f.git("add", "-f", "ignored/a.txt")
    check("an ignored file the agent staged is part of the change", f.said(), ["ignored/a.txt:1: write good"])
    w = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\n[ ! -f new.txt ] || { printf 'x%.0s' $(seq 6000); exit 1; }\n")
    w.write("new.txt", "x\n")
    check("a line of 6,000 characters is cut", [len(x) for x in w.said()], [1003])


def places():
    m = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\necho \"Entering directory '$PWD'\"; exit 1\n")
    m.write("new.txt", "x\n")
    check("an old problem that names the folder it ran in is not told as new", m.said(), [])
    t = Repo()
    t.env["TMPDIR"] = f"{t.dir}/work/tmp"
    t.write("tmp/a", "x\n")
    t.write("new.txt", "bad\n")
    check("a TMPDIR in the work folder: told", t.said(), ["new.txt:1: write good"])
    check("  and nothing of the check is left there", os.listdir(f"{t.dir}/work/tmp"), ["a"])
    s = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\ngit ls-files -s | grep -q ^160000 || { echo 'vendor/x: gone'; exit 1; }\n")
    s.git("update-index", "--add", "--cacheinfo", f"160000,{s.base},vendor/x")
    s.git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "sub")
    s.base = s.git("rev-parse", "HEAD").strip()
    s.session("agent-1")
    for n in range(2):
        s.write("new.txt", f"fine {n}\n")
        check("a submodule stays tracked in the copy", (s.said(), len(s.runs())), ([], n + 1))
    p = Repo(files={"src/json.py": "x = 1\n"})
    p.env["PYTHONPATH"] = f"{p.dir}/work/src"
    p.write("new.txt", "bad\n")
    check("a PYTHONPATH into the repo", p.said(), ["new.txt:1: write good"])


def killed():
    r = Repo("#!/usr/bin/env bash\ncd \"$(dirname \"$0\")/..\"\n[ ! -f new.txt ] || { touch \"$HOME/started\"; sleep 1; touch \"$HOME/ended\"; }\n", limit="30")
    r.write("new.txt", "x\n")
    with subprocess.Popen([sys.executable, f"{r.dir}/hook/edit_check.py", "text"], env=r.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as p:
        for _ in range(100):
            if os.path.exists(f"{r.dir}/home/started"):
                break
            time.sleep(0.1)
        p.terminate()
    check("an agent's CLI that ends the hook: recorded", (p.returncode, r.runs()), (0, [("stopped", "0")]))
    time.sleep(1.5)
    check("  and its check ends with it", os.path.exists(f"{r.dir}/home/ended"), False)
    s = Repo("#!/bin/sh\nsleep 0.3\n")
    s.env["TP_EDIT_TOTAL"] = "0.5"  # the first takes 0.6 or more: the base and the change
    for n in range(4):
        s.write("new.txt", f"{n}\n")
        s.said()
    check("all checks of a session have a limit together", len(s.runs()), 1)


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


for test in (telling, ways, untouched, harmless, leavings, not_the_agents, unusual, places, killed, broken):
    test()
print(f"{fails} failed")
sys.exit(1 if fails else 0)
