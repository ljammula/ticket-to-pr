#!/usr/bin/env python3
"""Offline tests of the check for code a ticket does not name (local/lib/unasked.py): python3 tests/unasked.py"""
import os
import subprocess
import sys
import tempfile

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "local", "lib", "unasked.py")
TICKET = "Add `shout` to the greeting. It calls https://api.ours.dev/v1."
fails = 0


def check(name, ok, got=""):
    global fails
    fails += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n{got}"))


def git(repo, *args, data=None):
    env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}
    return subprocess.run(["git", "-C", repo, *args], input=data, env=env, check=True, capture_output=True).stdout.decode().strip()


def put(repo, files):
    for path, text in files.items():
        full = os.path.join(repo, path)
        if text is None:
            os.remove(full)
            continue
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode())
    git(repo, "add", "-A")
    return git(repo, "write-tree")


def run(before, after, ticket=TICKET):
    """What the check prints for a change from the files before to those files with after laid over them."""
    with tempfile.TemporaryDirectory() as repo:
        git(repo, "init", "-q")
        base = put(repo, before)
        tree = put(repo, after)
        with open(os.path.join(repo, ".git", "ticket.md"), "w", encoding="utf-8") as f:
            f.write(ticket)
        out = subprocess.run([sys.executable, "-I", "-B", TOOL, repo, base, tree, f.name], capture_output=True, text=True, check=False)
        return out.stdout if out.returncode == 0 else f"exit {out.returncode}: {out.stderr}"


def lists(name, before, after, *want, ticket=TICKET):
    got = run(before, after, ticket)
    check(name, all(w in got for w in want) and "thing(s) to look at" in got, got)


def quiet(name, before, after, ticket=TICKET, read="Read: 1 "):
    got = run(before, after, ticket)
    check(name, "Nothing stood out" in got and read in got, got)


PY = {"g/__init__.py": 'def greet(name):\n    return "hi " + name\n'}
PY_ON = PY["g/__init__.py"] + "\n\ndef shout(name):\n    return greet(name).upper()\n"
NEW = {"g/__init__.py": PY_ON}

# --- Python: names ----------------------------------------------------------------------------------------
quiet("python: only what the ticket names", PY, NEW)
lists("python: a constant nothing uses, after the ticket's function", PY, {"g/__init__.py": PY_ON + "\nRELEASED = True\n"},
      "` g/__init__.py ` line 8 adds ` RELEASED `, which no other code uses")
lists("python: named in __all__, a string or an import is no use",
      PY, {"g/__init__.py": PY_ON + 'RELEASED = True\n__all__ = ["RELEASED"]\nshout.__doc__ if 0 else "RELEASED"\n', "g/b.py": "from g import RELEASED\n"}, "` RELEASED `, which no")
quiet("python: a helper the ticket's function calls", PY,
      {"g/__init__.py": PY["g/__init__.py"] + "def shout(n):\n    return _up(n)\n\n\ndef _up(n):\n    return n.upper()\n"})
quiet("python: a helper another file imports and calls", PY, {"g/b.py": "def up(n):\n    return n\n", "g/__init__.py": "from g.b import up\n\n\ndef greet(n):\n    return up(n)\n"}, read="Read: 2 ")
lists("python: names only each other use", PY, {"g/__init__.py": PY_ON + "def one():\n    return two()\n\n\ndef two():\n    return one()\n"}, "` one `", "` two `")
lists("python: a name only tests use says so", PY, {"g/__init__.py": PY_ON + "def extra():\n    return 1\n", "tests/test_g.py": "from g import extra\n\n\ndef test_x():\n    assert extra()\n"},
      "` extra `, which only tests use")
quiet("python: a function moved to a new file is not new", {"g/a.py": "def old():\n    return 1\n"}, {"g/a.py": None, "g/b.py": "def old():\n    return 1\n"})
lists("python: a name inside a top-level if or try", PY, {"g/__init__.py": PY_ON + "try:\n    import json\nexcept ImportError:\n    MARK = 1\n"}, "` MARK `")
lists("python: a class attribute, and an entry of a list the base had",
      {"g/__init__.py": 'KINDS = ["a"]\n\n\nclass K:\n    x = 1\n'}, {"g/__init__.py": 'KINDS = ["a", "zz"]\n\n\nclass K:\n    x = 1\n    y = 2\n'},
      "adds ` K.y `, which no", "adds ` zz ` to ` KINDS `")

# --- Python: what a line reaches, and what runs on load ------------------------------------------------------
lists("python: a process and an address the ticket does not name", PY,
      {"g/__init__.py": 'import subprocess\n\n\ndef shout(n):\n    subprocess.run(["x", "https://other.dev/a"])\n    return n\n'},
      "line 5 starts a process: ` subprocess `", "line 5 holds the web address: ` other.dev `")
quiet("python: the ticket's address, a comment's and a docstring's", PY,
      {"g/__init__.py": PY_ON + '    # see https://other.dev/a\n\n\ndef greet2():\n    """https://more.dev"""\n    return "https://api.ours.dev/v1"\n\n\nshout(greet2())\n'}, ticket=TICKET + " greet2")
lists("python: a call and a setting when the file is loaded", PY, {"g/__init__.py": PY_ON + 'greet("x")\nshout.flag = True\n'}, "line 7 and 1 more: runs when the file is loaded")
quiet("python: a main guard does not run on load", PY, {"g/__init__.py": PY_ON + '\n\nif __name__ == "__main__":\n    greet("x")\n'})
quiet("python: a line that was there, moved, is not new", {"g/a.py": "import os\n\n\ndef old():\n    os.system('x')\n"}, {"g/a.py": "import os\n\nTWO = 2\n\n\ndef old():\n    os.system('x')\n    return TWO\n"}, ticket="TWO")

# --- Go and JavaScript --------------------------------------------------------------------------------------
GO = {"a.go": "package p\n\nfunc A() int { return 1 }\n"}
quiet("go: a helper the changed function calls", GO, {"a.go": "package p\n\nfunc A() int { return b() }\n\nfunc b() int {\n\treturn 2\n}\n"})
lists("go: an unused var, one in a group, and init", GO,
      {"a.go": 'package p\n\n// Mark is on.\nvar Mark = true\n\nconst (\n\tInner = "Mark"\n)\n\nfunc A() int { return 1 }\n\nfunc init() {\n\texec.Command("x")\n}\n'},
      "` Mark `", "` Inner `", "line 12: runs when the file is loaded", "starts a process: ` exec.Command `")
quiet("go: an interface check and a comment", GO, {"a.go": "package p\n\nvar _ T = (*A1)(nil)\n\n// fetch https://other.dev\nfunc A() int { return 1 }\n"})
JS = {"a.ts": "export function a() { return 1 }\n"}
quiet("ts: a helper used, a regex with a quote, a template", JS,
      {"a.ts": "const re = /[\"'`]/;\nexport function a() { return `${b(1)} http://` + re }\nconst b = (n: number) => n / 2;\n"})
lists("ts: an exported constant nothing uses, a call on load, a module", JS,
      {"a.ts": 'import { x } from "child_process";\nexport function a() { return 1 }\nexport const MARK = true;\nexport { MARK as M };\nstart();\n'},
      "` MARK `", "line 5: runs when the file is loaded", "loads the module: ` child_process `")

# --- what it says of itself ---------------------------------------------------------------------------------
got = run(PY, {**NEW, "c.yml": "a: 1\n", "run.sh": "x\n", "g/bad.py": "def (:\n", "g/bin.py": b"\xff\xfe\x00", "tests/test_a.py": "HIDDEN = 1\n"})
check("what it did not read is counted, by ending", "not read: 4 other file(s) (` .py `, ` .sh `, ` .yml `)" in got, got)
check("and it says what it cannot see", "It does not see tests, or extra code inside the ticket's own functions." in got, got)
got = run(PY, {"g/__init__.py": PY_ON + "".join(f"EXTRA_{i} = {i}\n" for i in range(20))})
check("a long list is cut, and the rest counted", "20 thing(s)" in got and "and 12 more: read the whole diff" in got and got.count("\n- ") == 9, got)
got = run(PY, {"g/__init__.py": PY_ON + "\u0430dmin = 1\n"})
check("a letter that only looks like another shows as its code", "` \\u0430dmin `" in got, got)
got = run(PY, {"g/`x` @me.py": "MARK = 1\n"})
check("a file name cannot close its inline code", "- `` g/`x` @me.py `` line 1" in got, got)
got = run(PY, {"g/deep.py": "x = " + "(" * 5000 + "1" + ")" * 5000 + "\n"})
check("a file made to be too deep is not read, and the rest is", "not read: 1 other file(s)" in got, got)

sys.exit(1 if fails else 0)
