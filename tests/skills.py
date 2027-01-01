#!/usr/bin/env python3
"""Offline tests of the skill list (local/lib/skills.py), on throwaway repos: python3 tests/skills.py"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
TMP = tempfile.TemporaryDirectory()
ENV = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull}
AGENTS = ("claude", "codex", "copilot", "opencode", "pi", "external")
fails = 0


def check(name, got, want):
    global fails
    fails += got != want
    print(("ok   " if got == want else "FAIL ") + name + ("" if got == want else f"\n  want {want!r}\n  got  {got!r}"))


def git(repo, *args):
    subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", *args], check=True, env=ENV, stdout=subprocess.DEVNULL)


def repo(files, links=()):
    d = tempfile.mkdtemp(dir=TMP.name)
    git(d, "init", "-q")
    for path, text in files.items():
        os.makedirs(os.path.dirname(f"{d}/{path}") or d, exist_ok=True)
        with open(f"{d}/{path}", "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode())
    for path, target in dict(links).items():
        os.makedirs(os.path.dirname(f"{d}/{path}") or d, exist_ok=True)
        os.symlink(target, f"{d}/{path}")
    git(d, "add", "-A")
    git(d, "commit", "-q", "--allow-empty", "-m", "base")
    return d


def skill(name="x", desc="does x", more=""):
    return f"---\nname: {name}\ndescription: {desc}\n{more}---\nbody\n"


def run(d, agent, *kit):
    p = subprocess.run([sys.executable, f"{ROOT}/local/lib/skills.py", d, "HEAD", agent, *kit], stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=ENV)
    if p.returncode:
        return None, p.stderr.decode().strip()
    text, warnings, end = p.stdout.decode().split("\0")
    assert end == ""
    return text, warnings


def listed(d, agent, *kit):
    return [line for line in run(d, agent, *kit)[0].splitlines() if line.startswith("- ")]


def who(d, *kit):
    return " ".join(a for a in AGENTS if listed(d, a, *kit))


A, C = ".agents/skills/x/SKILL.md", ".claude/skills/x/SKILL.md"
new, old = repo({A: skill()}), repo({C: skill()})
check("no skills: nothing is added", run(repo({"f": "x"}), "codex"), ("", ""))
check("listed by name, description and path", listed(new, "pi"), [f"- x: does x ({A})"])
check("one in .claude/skills too", listed(old, "pi"), [f"- x: does x ({C})"])
check("told to every agent that does not list .agents/skills itself", who(new), "claude codex pi external")
check("  and .claude/skills", who(old), "codex pi external")
link = repo({A: skill()}, {".claude/skills": "../.agents/skills"})
check(".claude/skills as a link: claude lists them itself", who(link), "codex pi external")
check("  by its path in .agents", listed(link, "pi"), [f"- x: does x ({A})"])
check("  but not with a local kit, which puts a folder in the link's place", who(link, "kit"), "claude codex pi external")
check(".claude as a link to .agents", who(repo({A: skill()}, {".claude": ".agents"})), "codex pi external")
check(".agents/skills as a link to .claude/skills", who(repo({C: skill()}, {".agents/skills": "../.claude/skills"})), "codex pi external")
check("one skill linked from .claude/skills", who(repo({A: skill()}, {".claude/skills/x": "../../.agents/skills/x"})), "codex pi external")
check("in both folders: .agents wins, once", listed(repo({A: skill(desc="new"), C: skill(desc="old")}), "pi"), [f"- x: new ({A})"])
check("a link out of the repo is not followed", run(repo({"f": "x"}, {".agents/skills": "/etc", ".claude/skills": "../../up"}), "pi"),
      ("", "\n".join(f"skills left out, {p} is a link that leads out of .agents and .claude" for p in (".agents/skills", ".claude/skills"))))
check("a link in a circle ends", run(repo({"f": "x"}, {".agents/skills": "../.claude/skills", ".claude/skills": "../.agents/skills"}), "pi")[0], "")
out = repo({"docs/y/SKILL.md": skill("y"), A: skill()}, {".agents/skills/y": "../../docs/y"})
check("a skill linked from elsewhere in the repo: left out with a warning", (len(listed(out, "pi")), run(out, "pi")[1]),
      (1, "skill left out, '.agents/skills/y' is a link that leads out of .agents and .claude"))
check("  not for an agent that follows it itself", run(out, "copilot"), ("", ""))
both = repo({A: skill(), C: skill()})
check("the same skill in both folders: claude lists one itself", who(both), "codex pi external")
odd = repo({f"{A}/a": "x", ".agents/skills/y/SKILL.md": skill("y")}, {b".agents/skills/z".decode(): os.fsdecode(b"caf\xe9")})
check("a SKILL.md that is a folder, and a link that is not UTF-8: left out, the rest listed", (listed(odd, "pi"), run(odd, "pi")[1].count("\n")),
      (["- y: does x (.agents/skills/y/SKILL.md)"], 1))
noname = repo({A: "---\ndescription: does x\n---\n"})
check("no name: opencode does not list it, so it is told", who(noname), "claude codex opencode pi external")
colon = repo({A: skill(desc="Tides: use it")})
check("a colon in an unquoted description: nor does copilot", who(colon), "claude codex copilot pi external")
check("  quoted: it does", who(repo({A: skill(desc='"Tides: use it"')})), "claude codex pi external")
check("the kit's own two are the prompt's to name", listed(repo({f".agents/skills/{n}/SKILL.md": skill(n) for n in ("tdd", "before-done", "z")}), "pi"),
      ["- z: does x (.agents/skills/z/SKILL.md)"])
check("disable-model-invocation: not listed", run(repo({A: skill(more="disable-model-invocation: true\n")}), "pi"), ("", ""))
check("  with a comment after it", run(repo({A: skill(more="disable-model-invocation: true # by hand\n")}), "pi"), ("", ""))
check("  false: listed", len(listed(repo({A: skill(more="disable-model-invocation: false\n")}), "pi")), 1)
for name, desc, want in (("with a comment", "one #2 # a note", "one"), ("folded with a comment", "> # a note\n  one", "one"), ("folded", ">-\n  one\n  two", "one two"), ("block", "|\n  one\n\n  two", "one two"), ("quoted", '"a: \\"b\\""', 'a: "b"'),
                         ("single-quoted", "'it''s'", "it's"), ("over two lines", "one\n  two", "one two"), ("with a control character", "a\x1b[2Jb", "a [2Jb"),
                         ("none", "", "no description")):
    check(f"description, {name}", listed(repo({A: skill(desc=desc)}), "pi"), [f"- x: {want} ({A})"])
check("no front matter", listed(repo({A: "just text\n"}), "pi"), [f"- x: no description ({A})"])
check("CRLF line ends", listed(repo({A: skill().replace("\n", "\r\n")}), "pi"), [f"- x: does x ({A})"])
check("a folder without a SKILL.md is none", run(repo({".agents/skills/x/a.md": "x", ".agents/skills/README.md": "x"}), "pi"), ("", ""))
text, warnings = run(repo({A: b"\xff", ".agents/skills/y/SKILL.md": skill("y")}), "pi")
check("not UTF-8: left out with a warning, the rest listed", (text.count("\n- "), warnings), (1, f"skill left out, {A} is not UTF-8 text"))
check("a name that is not plain: left out with a warning", run(repo({".agents/skills/a b/SKILL.md": skill()}), "pi"),
      ("", "skill left out, its name is not plain: 'a b'"))
many = repo({f".agents/skills/s{i}/SKILL.md": skill(f"s{i}", "d" * 2500) for i in range(5)})
text, warnings = run(many, "pi")
check("past 8,000 bytes: cut at a whole skill", (len(text.encode()) <= 8000, text.count("\n- "), text.endswith("s2/SKILL.md)")), (True, 3, True))
check("  and the ones left out are named", warnings, "skills not listed for the agent, past 8,000 bytes: s3, s4")
edge = repo({f".agents/skills/s{i}/SKILL.md": skill(f"s{i}", "d" * 3880) for i in range(2)})
text, warnings = run(edge, "pi")
check("  the words before the list count too", (len(text.encode()) <= 8000, text.count("\n- ")), (True, 1))
with open(f"{new}/{A}", "w") as f:
    f.write(skill(desc="changed since"))
check("read from the commit, not the work tree", listed(new, "pi"), [f"- x: does x ({A})"])
check("a commit that cannot be read stops the run", run(os.path.join(TMP.name, "none"), "pi"), (None, "the skills could not be read from Git"))

print(f"{fails} failed")
sys.exit(fails > 0)
