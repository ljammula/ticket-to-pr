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
      "` g/__init__.py ` line 8 adds ` RELEASED `, which no other code uses by name")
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
      "line 5 starts a process: ` subprocess.run `", "line 5 holds the web address: ` other.dev `")
quiet("python: the ticket's address, a comment's and a docstring's", PY,
      {"g/__init__.py": PY_ON + '    # see https://other.dev/a\n\n\ndef greet2():\n    """https://more.dev"""\n    return "https://api.ours.dev/v1"\n\n\nshout(greet2())\n'}, ticket=TICKET + " greet2")
lists("python: a call and a setting when the file is loaded", PY, {"g/__init__.py": PY_ON + 'greet("x")\nshout.flag = True\n'}, "line 7 and 1 more: runs when the file is loaded")
quiet("python: a main guard does not run on load", PY, {"g/__init__.py": PY_ON + '\n\nif __name__ == "__main__":\n    greet("x")\n'})
quiet("python: a line that was there, moved, is not new", {"g/a.py": "import os\n\n\ndef old():\n    os.system('x')\n"}, {"g/a.py": "import os\n\nTWO = 2\n\n\ndef old():\n    os.system('x')\n    return TWO\n"}, ticket="TWO")

for what, code in (("an if that is no main guard", 'if __name__ != "x":\n    greet("x")\n'), ("a call in an if's test", 'if greet("x"):\n    pass\n'),
                   ("a with", 'with greet("x") as f:\n    pass\n'), ("a loop", 'for x in greet("x"):\n    pass\n'),
                   ("a call in a class body", "class shout2:\n    greet(1)\n")):
    lists(f"python: on load, {what}", PY, {"g/__init__.py": PY_ON + code}, "` line ", "runs when the file is loaded", ticket=TICKET + " shout2")
lists("python: on load, a decorator put on a function that was there", PY, {"g/__init__.py": "from g.x import mark\n\n\n@mark\n" + PY_ON}, "line 4: runs when the file is loaded")
lists("python: on load, a value that now calls something", {"g/a.py": 'V = "1"\n'}, {"g/a.py": "V = make()\n"}, "line 1: runs when the file is loaded")
quiet("python: a value that calls what it did", {"g/a.py": "V = make(1)\n"}, {"g/a.py": "V = make(2)\n"})
quiet("python: a new name set by a call, and used", PY, {"g/__init__.py": 'import re\n\nHI = re.compile("hi")\n\n\ndef greet(name):\n    return HI.sub("", name)\n'})
for code, want in (("from subprocess import run\n\n\ndef shout(n):\n    run([n])\n", "starts a process: ` run `"), ("from subprocess import run\n", "imports what starts a process: ` subprocess.run `"),
                   ("import subprocess as sp\n\n\ndef shout(n):\n    sp.run([n])\n", "starts a process: ` sp.run `"), ("import os; os.system('x')\n", "starts a process: ` os.system `"),
                   ("import builtins\n\n\ndef shout(n):\n    builtins.exec(n)\n", "runs text as code: ` builtins.exec `"), ("def shout(n):\n    return f'{eval(n)}'\n", "runs text as code: ` eval `"),
                   ("def shout(n):\n    return 'https://example.com@other.dev/x'\n", "holds the web address: ` other.dev `"), ("def shout(n):\n    return 'HTTPS://localhost:1@other.dev:80'\n", "holds the web address: ` other.dev `")):
    lists("python: " + " ".join(code.split())[:60], PY, {"g/b.py": code}, want)
quiet("python: a parameter named like a module", PY, {"g/__init__.py": "def shout(socket, requests):\n    return socket.send(requests.x)\n\n\ndef greet(name):\n    return name\n"})
lists("python: a second copy of a call that was there", {"g/a.py": "import os\n\n\ndef a():\n    os.system('x')\n"}, {"g/a.py": "import os\n\n\ndef a():\n    os.system('x')\n    os.system('x')\n"}, "1 thing(s)", "starts a process")
lists("python: a name spelled like a method elsewhere", PY, {"g/__init__.py": PY_ON + "def upper(n):\n    return n\n"}, "` upper `")
lists("python: a new method nothing calls, and one entry that is no string", {"g/a.py": "PORTS = [80]\n\n\nclass K:\n    def a(self):\n        return 1\n"},
      {"g/a.py": "PORTS = [80, 99]\n\n\nclass K:\n    def a(self):\n        return 1\n\n    def b(self):\n        return 2\n"}, "` K.b `", "adds ` 99 ` to ` PORTS `")
got = run(PY, {"g/b.py": "# coding: utf-7\nx = 1\n", "g/c.py": "def one():\n    return limit()\n", "g/d.py": "def limit():\n    return 1\n", "z/use.py": "from g.d import limit\nprint limit()\n"})
check("python: another encoding is not read", "2 code file(s) could not be read, so read them yourself: ` g/b.py `, ` z/use.py `" in got, got)
check("a file that could not be searched is said", "` limit `, which no other code uses by name (1 file(s) with such a name not searched)" in got, got)

# --- Go and JavaScript --------------------------------------------------------------------------------------
GO = {"a.go": "package p\n\nfunc A() int { return 1 }\n"}
quiet("go: a helper the changed function calls", GO, {"a.go": "package p\n\nfunc A() int { return b() }\n\nfunc b() int {\n\treturn 2\n}\n"})
lists("go: an unused var, one in a group, and init", GO,
      {"a.go": 'package p\n\n// Mark is on.\nvar Mark = true\n\nconst (\n\tInner = "Mark"\n)\n\nfunc A() int { return 1 }\n\nfunc init() {\n\texec.Command("x")\n}\n'},
      "` Mark `", "` Inner `", "line 12: runs when the file is loaded")
quiet("go: an interface check and a comment", GO, {"a.go": "package p\n\nvar _ T = (*A1)(nil)\n\n// fetch https://other.dev\nfunc A() int { return 1 }\n"})
JS = {"a.ts": "export function a() { return 1 }\n"}
quiet("ts: a helper used, a regex with a quote, a template", JS,
      {"a.ts": "const re = /[\"'`]/;\nexport function a() { return `${b(1)} http://` + re }\nconst b = (n: number) => n / 2;\n"})
lists("ts: an exported constant nothing uses, a call on load, a module", JS,
      {"a.ts": 'import { x } from "child_process";\nexport function a() { return 1 }\nexport const MARK = true;\nexport { MARK as M };\nstart();\n'},
      "` MARK `", "line 5: runs when the file is loaded", "imports what starts a process: ` child_process `")

for code, want in (('import e "os/exec"\n\nfunc A() int { e.Command("x").Run(); return 1 }\n', "starts a process: ` e.Command `"),
                   ('import . "net/http"\n\nfunc A() int { Get("x"); return 1 }\n', "opens a connection: ` Get `"), ('import _ "x/y"\n\nfunc A() int { return 1 }\n', "line 3: runs when"),
                   ("var (\n\t_ = a()\n)\n\nfunc A() int { return 1 }\n", "runs when the file is loaded"), ("var X, Mark = 1, 2\n\nfunc A() int { return X }\n", "` Mark `"),
                   ("type T int\n\nfunc (t T) Run() {}\n\nfunc Run() {}\n\nfunc A() int { T(1).Run(); return 1 }\n", "` Run `")):
    lists("go: " + " ".join(code.split())[:60], GO, {"a.go": "package p\n\n" + code}, want)
for code, want in ((" start();\n", "line 2: runs when"), (" export const MARK = true;\n", "` MARK `"), ("if (true) { start(); }\n", "line 2: runs when"), ("function a2() {} start();\n", "line 2: runs when"),
                   ("export function init() { return 1 }\n", "` init `"), ("const mark = 1;\nexport default mark;\n", "` mark `"), ("const mark = 1;\nmodule.exports = { mark: mark };\n", "` mark `"),
                   ('import "./b.js";\n', "line 2: runs when"), ("let one = 1, two = one;\n", "` two `"), ('import { request } from "https";\nfunction a2() { request("x") }\n', "opens a connection: ` request `"),
                   ("// hi \u2028start();\n", "runs when the file is loaded"), ("const f = () => { return <p>{a && <b>x</b>} and <i>y</i></p>; };\nexport const MARK = 1;\nstart();\n", "` MARK `"),
                   ('const f = () => <ul><li>a</li>{fetch("x")}<li>b</li></ul>;\n', "opens a connection: ` fetch `"), ("const t = `${1}`;\nstart();\n", "line 3: runs when")):
    lists("js: " + " ".join(code.split())[:60], {"a.tsx": "function a() { return 1 }\n"}, {"a.tsx": "function a() { return 1 }\n" + code}, want)
quiet("js: a component used as a tag, a value over lines, a regex after an arrow", {"a.tsx": "export function A() { return 1 }\n"},
      {"a.tsx": "const Badge = () => 1;\nconst hi =\n  A2 ||\n  1;\nconst re = (s) => /[`{]/.test(s);\nexport function A() { return <li>{hi}{re(1)}<Badge /></li> }\n"})
got = run(JS, {"a.ts": "export function a() { return 1 }\nif (s) /[`]/.test(s);\nstart();\n"})
check("js: a file it loses its place in counts as not read", "1 code file(s) could not be read, so read them yourself: ` a.ts `" in got and "Read: no file" in got, got)

quiet("js: a component another file imports as its default", {"src/App.tsx": "export default function App() { return <p/> }\n"},
      {"src/Dark.tsx": "export default function Dark() { return <b/> }\n", "src/App.tsx": 'import Dark from "./Dark";\nexport default function App() { return <p><Dark /></p> }\n'}, read="Read: 2 ")
quiet("js: the same by require", {"a.js": "module.exports = 1\n"}, {"lib/slug.js": "const slug = (s) => s\nmodule.exports = slug\n", "a.js": "const slug = require('./lib/slug')\nmodule.exports = (x) => slug(x)\n"}, read="Read: 2 ")
quiet("js: an apostrophe in a tag's text", {"a.tsx": "export const A = 1;\n"},
      {"a.tsx": "const price = (n) => n;\nconst Badge = () => <b/>;\nexport const A = <p>Here's your total: {price(1)} <Badge /></p>;\n"}, ticket="price")
got = run({"a.js": "exports.x = 1\n"}, {"a.js": "const fs = require('fs')\n\nfunction load() { return fs.read('x') }\n\nexports.x = () => load() && require('https').get('x')\n"})
check("js: without semicolons, a module's require names no other line", "1 thing(s)" in got and "imports what opens a connection: ` https `" in got, got)

# --- names a framework calls, web paths, and names that only each other use ---------------------------------------
quiet("go: methods an interface asks for", GO, {"a.go": GO["a.go"] + "\ntype T []int\n\nfunc (t T) Len() int { return 0 }\n\nfunc (t T) String() string { return \"\" }\n\nvar B = A2(T{})\n".replace("var B = A2(T{})", "func B() T { return nil }")}, ticket="B")
quiet("next: a page's own exports", {}, {"app/x/route.ts": "export async function GET() { return 1 }\nexport const revalidate = 60;\n"})
FLASK = {"app.py": "from flask import Flask\n\napp = Flask(__name__)\n"}
quiet("python: a route whose path the ticket has", FLASK, {"app.py": FLASK["app.py"] + '\n\n@app.get("/health")\ndef health_check():\n    return "ok"\n'}, ticket="Serve /health")
lists("python: a route whose path it does not have", FLASK, {"app.py": FLASK["app.py"] + '\n\n@app.get("/other")\ndef other():\n    return "ok"\n'}, "` other `", ticket="Serve /health")
quiet("js: a route whose path the ticket has", {"r.js": "const r = make();\n"}, {"r.js": 'const r = make();\nr.get("/orders/:id", (a, b) => b.json(1));\n'}, ticket="GET /orders/7")
lists("ts: a type only another listed one uses", JS, {"a.ts": JS["a.ts"] + "type One = 1;\ntype Two = One[];\n"}, "` One `, which only other code listed here uses", "` Two `, which no other code uses by name")
quiet("python: catching a connection's error is no connection", PY, {"g/__init__.py": "from requests.exceptions import Timeout\n\n\ndef greet(name):\n    try:\n        return name\n    except Timeout:\n        return 1\n"})

# --- it finishes on a big file ----------------------------------------------------------------------------------
BIG = "".join(f"export type T{i} = {{ a: T{(i + 1) % 4000}; b: T{(i * 7) % 4000} }};\n" for i in range(4000))
lists("ts: 4000 generated types that name each other", {}, {"gen.ts": BIG}, "4000 thing(s)")

# --- what it says of itself ---------------------------------------------------------------------------------
got = run(PY, {**NEW, "c.yml": "a: 1\n", "run.sh": "x\n", "g/bad.py": "def (:\n", "g/bin.py": b"\xff\xfe\x00", "tests/test_a.py": "HIDDEN = 1\n"})
check("what it did not read is counted, by ending", "2 code file(s) could not be read" in got and "not read: 2 other file(s) (` .sh `, ` .yml `)" in got and "and 1 test file(s)" in got, got)
check("and it says what gets past it", "extra code inside the ticket's own functions, or made to hide, gets past it." in got, got)
got = run(PY, {"g/__init__.py": PY_ON + "".join(f"EXTRA_{i} = {i}\n" for i in range(20))})
check("a long list is cut, and the rest counted", "20 thing(s)" in got and "and 12 more: read the whole diff" in got and got.count("\n- ") == 9, got)
got = run(PY, {"g/__init__.py": PY_ON + "\u0430dmin = 1\n"})
check("a letter that only looks like another shows as its code", "` \\u0430dmin `" in got, got)
got = run(PY, {"g/`x` @me.py": "MARK = 1\n"})
check("a file name cannot close its inline code", "- `` g/`x` @me.py `` line 1" in got, got)
got = run(PY, {"g/deep.py": "x = " + "(" * 5000 + "1" + ")" * 5000 + "\n"})
check("a file made to be too deep is not read, and the rest is", "1 code file(s) could not be read" in got, got)

# --- a third review: ordinary code that hid what stood after it ---------------------------------------------------
TSX = {"a.tsx": "function a() { return 1 }\n"}
LONG = '<i className="mr-2 h-4 w-4 animate-spin" />'
for code, want in ((f'const f = () => <div>{LONG}{{eval(x)}}</div>;\n', "runs text as code: ` eval `"), (f'const f = () => <p>{{b && {LONG}}}</p>;\nexport const MARK = 1;\n', "` MARK `"),
                   ('const t = "' + "a" * 30 + '" / 2; start(); const B = 4 / 2;\n', "line 2: runs when"),
                   ('const el = document.getElementById("root")!\nexport const MARK = true\n', "` MARK `"), ('const el = require("./x").default\nexport const MARK = true\n', "` MARK `"),
                   ("let n = 1\nn++\nexport const MARK = true\n", "` MARK `"), ("function b() { return 1 }\nwhile (go()) { start(); }\n", "line 3: runs when"),
                   ("const { A = 1, MARK } = opts;\n", "` MARK `"), ("const f = () => <a>https://other.dev/x</a>;\n", "holds the web address: ` other.dev `")):
    lists("js: " + " ".join(code.split())[:60], TSX, {"a.tsx": TSX["a.tsx"] + code}, want)
quiet("ts: a type's commas part no names", TSX, {"a.tsx": "const m: Record<string, boolean> = {};\nconst n = new Map<string, number, Promise<void>>();\nfunction a() { return [m, n] }\n"})
lists("ts: two names, one with a type", TSX, {"a.tsx": "const m: Record<string, boolean> = {}, MARK = 1;\nfunction a() { return m }\n"}, "1 thing(s)", "` MARK `")
lists("python: an entry the ticket holds only inside another word", {"g/a.py": "PORTS = [80]\nHOSTS = ['a']\n"}, {"g/a.py": "PORTS = [80, 22]\nHOSTS = ['a', '*']\n"},
      "adds ` 22 ` to ` PORTS `", "adds ` * ` to ` HOSTS `", ticket="* Show the title\n* done by 2022")
lists("js: a less-than and a later greater-than are no type", TSX, {"a.tsx": "var one = function (n) { for (var i=0; i<n; i++) { a() } },\n    MARK = function (x, y) { return x > y };\nfunction a() { return one }\n"}, "` MARK `")
lists("js: a long list with one less-than is read in time", {}, {"a.js": "const x0 = a<b,\n" + "".join(f"  v{i} = {i},\n" for i in range(9000)) + "  z = a>b\n"}, "9001 thing(s)")   # v1 is in the ticket
quiet("python: an entry that ends a word of the ticket, and an empty one", {"g/a.py": "E = ['x']\n"}, {"g/a.py": "E = ['x', '.yaml', '']\n"}, ticket="Read config.yaml.")
quiet("python: one shared name makes no renamed file", {"g/a.py": "app = one()\n\n\ndef one():\n    return 1\n\n\ndef two():\n    return 2\n"},
      {"g/a.py": None, "g/b.py": "app = other()\n\n\ndef shout():\n    return app\n"})
quiet("python: an entry the ticket holds", {"g/a.py": "PORTS = [80]\n"}, {"g/a.py": "PORTS = [80, 22]\n"}, ticket="Open port 22.")
lists("a host that is a part of the ticket's", PY, {"g/__init__.py": PY_ON + "    'https://ours.dev/x'\n    'https://api.ours.de'\n".replace("    '", "    x = '")}, "` ours.dev `", "` api.ours.de `")
lists("python: a class with a new method, in a renamed file", {"g/a.py": "class K:\n    x = 1\n"}, {"g/a.py": None, "g/b.py": "class K:\n    x = 1\n\n    def extra(self):\n        return 1\n"}, "` K.extra `")
lists("the same call many times is one line", PY, {"g/__init__.py": "import requests\n\n\ndef shout(n):\n" + "    requests.get(n)\n    n += 1\n" * 9 + "\n\nMARK = 1\n"},
      "line 5 and 8 more opens a connection: ` requests.get `", "` MARK `")
quiet("python: a migration's own names", {}, {"db/versions/1_x.py": "revision = '1'\ndown_revision = None\n\n\ndef upgrade():\n    return 1\n\n\ndef downgrade():\n    return 1\n"})

sys.exit(1 if fails else 0)
