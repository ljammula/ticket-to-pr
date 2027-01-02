"""Refuse an agent's step before it runs, in its box: a change to a protected path, or one of a few commands that only do
harm there. refuse.py <text|stderr|copilot> reads the tool call as JSON on stdin; local/lib/hooks.sh mounts this folder.

Beside it, from the runner: refuse.json {"protected", "agents_home": the guard's own patterns, "plan": the run's plan folder,
"base": commit}. It reads a command as written, so a script or a variable gets past it: it saves the agent a lost attempt,
and the guard still decides. Whatever goes wrong here lets the step through. To add a command: one line in COMMANDS, and a
case for it and for its harmless neighbours in tests/refuse.py.
"""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.realpath(os.environ.get("TP_HOOK_WORK", "/work"))
HOME = os.path.expanduser("~")
EDITS = {"edit", "multiedit", "write", "notebookedit", "create", "str_replace", "insert", "str_replace_editor", "apply_patch"}
PATHS = ("file_path", "filePath", "notebook_path", "path")
SHELLS = {"sh", "bash", "dash", "zsh"}
PREFIXES = {"{", "!", "then", "do", "else", "if", "while", "until", "time", "sudo", "env", "command", "exec", "nohup", "xargs"}
PATCHED = re.compile(r"^\*\*\* (?:(?:Add|Update|Delete) File|Move to): (.+?)\s*$", re.M)
HEREDOC = re.compile(r"(?<!<)<<(-?)[ \t]*\\?(['\"]?)([A-Za-z_][\w.]*)\2")
TOKEN = re.compile(r"""
    (?P<skip>\\\n|[ \t]+|\d*>&\d-?|\d*<&\d-?)
  | (?P<to>&>>?|\d*>>?\|?)
  | (?P<from><<<|<<-?|\d*<(?!\())
  | (?P<end>[;&|()\n<]+)
  | (?P<word>(?:'[^']*'|"(?:[^"\\]|\\.)*"|\\.|[^\s;&|()<>'"\\]|['"\\])+)
""", re.X | re.S)


class Step:
    """One simple command: its words, the files it writes by redirect, the folder it runs in (None: not known), its place in a pipe."""

    def __init__(self, cwd, piped):
        self.words, self.outs, self.cwd, self.piped = [], [], cwd, piped

    def strip(self):
        """Without what only wraps the command: FOO=1 sudo timeout 60 git push."""
        w = self.words
        while w and (w[0] in PREFIXES or re.match(r"\w+=", w[0]) or w[0] == "timeout"):
            timed = w.pop(0) == "timeout"
            while timed and w and re.match(r"-|[\d.]+[smhd]?$", w[0]):
                w.pop(0)
        if w:
            w[0] = os.path.basename(w[0])


def plain(word):
    """A word as the shell would pass it on, its variables left in."""
    return re.sub(r"'([^']*)'|\"((?:[^\"\\]|\\.)*)\"|\\(.)",
                  lambda m: m[1] if m[1] is not None else re.sub(r"\\([\"\\$`])", r"\1", m[2]) if m[2] is not None else m[3], word, flags=re.S)


def without_heredocs(text):
    """A command without the text it writes: a document that names a command does not run it."""
    lines, out = text.split("\n"), []
    while lines:
        out.append(lines.pop(0))
        for dash, _, end in HEREDOC.findall(out[-1]):
            at = [i for i, line in enumerate(lines) if (line.lstrip("\t") if dash else line) == end]
            if at:
                del lines[:at[0] + 1]
    return "\n".join(out)


def place(word, cwd):
    """The path a word names, or None when only the shell knows."""
    word = re.sub(r"^(~|\$HOME|\$\{HOME\})(?=/|$)", lambda _: HOME, word)
    word = re.sub(r"^(\$PWD|\$\{PWD\})(?=/|$)", ".", word)
    if re.search(r"[$`]", word) or cwd is None and not word.startswith("/"):
        return None
    return os.path.normpath(os.path.join(cwd or "/", word))


def steps(text, cwd):
    """The simple commands of a shell command, those of sh -c and eval included."""
    step, outer, comes, done = Step(cwd, False), [], None, []
    text = re.sub(r"\"?\$\(git rev-parse --show-toplevel\)\"?", WORK, without_heredocs(text))
    text = re.sub(r"(^|[ \t;&|()])#[^\n]*", r"\1", text, flags=re.M)
    for m in [*TOKEN.finditer(text), None]:
        kind = m.lastgroup if m else "end"
        if kind == "word":
            word = plain(m[0])
            if comes == "to":
                step.outs.append(word)
            elif not comes:
                step.words.append(word)
            comes = None
        elif kind in ("to", "from"):
            comes = kind
        elif kind == "end":
            step.strip()
            done += [step, *inner(step)]
            cwd = step.cwd
            if step.words[:1] == ["cd"]:
                cwd = place((step.words[1:] or ["~"])[-1], cwd)
            for mark in m[0] if m else "":
                if mark == "(":
                    outer.append(cwd)
                elif mark == ")" and outer:
                    cwd = outer.pop()
            step, comes = Step(cwd, bool(m) and m[0].strip() in ("|", "|&")), None
    return done


def inner(step):
    w = step.words
    if w[:1] == ["eval"]:
        return steps(" ".join(w[1:]), step.cwd)
    if w and w[0] in SHELLS:
        for i, word in enumerate(w[1:-1], 1):
            if re.fullmatch(r"-[a-z]*c", word):
                return steps(w[i + 1], step.cwd)
    return []


def flags(words, short, *long):
    return any(w in long or re.match(r"-[A-Za-z]*[" + short + "]", w) for w in words)


def names(words):
    """The arguments that are no options."""
    return [w for w in words if not w.startswith("-") or w == "-"]


# --- the commands -------------------------------------------------------------------------------------------------

def git_call(step):
    """(subcommand, its arguments, the folder) of a git command on the work tree; None for any other."""
    w, where = step.words[1:], step.cwd
    while w and w[0].startswith("-"):
        option = w.pop(0)
        if option in ("-C", "-c", "--git-dir", "--work-tree") and w:
            value = w.pop(0)
            where = place(value, where) if option == "-C" else where
    here = where is not None and (where + "/").startswith(WORK + "/")
    return (w[0], w[1:], where) if step.words[:1] == ["git"] and w and here else None


def whole(words, where):
    """Whether the paths among a git command's arguments take in the whole work tree."""
    return any(w in (":/", ":", "*") or place(w, where) == WORK for w in names(words))


def pushes(step, _):
    call = git_call(step)
    return call and call[0] == "push"


def discards(step, _):
    sub, args, where = git_call(step) or ("", [], None)
    if sub == "reset":
        return "--hard" in args
    if sub == "clean":
        paths = names(args)
        return flags(args, "f", "--force") and not flags(args, "nX", "--dry-run") and (not paths or whole(paths, where))
    if sub == "checkout":
        return whole(args, where) or flags(args, "f", "--force")
    return sub == "restore" and whole(args, where) and (flags(args, "W", "--worktree") or not flags(args, "S", "--staged"))


def wipes(step, _):
    if step.words[:1] != ["rm"] or not flags(step.words[1:], "rR", "--recursive"):
        return False
    for word in names(step.words[1:]):
        at = place(re.sub(r"(^|/)(\*|\.\*|\.\[\^?!?\.\]\*)$", r"\1", word) or ".", step.cwd)
        if at and (at == f"{WORK}/.git" or any((root + "/").startswith(at.rstrip("/") + "/") for root in (WORK, HOME))):
            return True
    return False


def runs_download(step, before):
    w = step.words
    if not w:
        return False
    if w[0] in SHELLS and any(re.search(r"(\$\(|`)\s*(curl|wget)\b", word) for word in w[1:]):
        return True
    bare = not [a for a in w[1:] if a != "-" and not a.startswith("-")] and not flags(w[1:], "c") if w[0] in SHELLS else \
        re.fullmatch(r"(python|node|perl|ruby)[\d.]*", w[0]) and not w[1:] or w[1:] == ["-"]
    return step.piped and bare and any(b.words[:1] in (["curl"], ["wget"]) for b in before)


COMMANDS = [
    (pushes, "git push: the runner publishes your work once the checks pass, and this box has no sign-in to push with. Leave the change in the work tree."),
    (discards, "this throws away every uncommitted change, and nothing of this ticket is committed yet. Undo by name instead: "
               "git checkout -- <file> for a file the repo has, rm <file> for a new one."),
    (wipes, "this deletes the whole repository, its .git or your home folder. Delete the files or folders you mean by name."),
    (runs_download, "this runs a script from the network that nobody has read. Use the repo's package manager, or a tool that is already here."),
]


# --- the protected paths ------------------------------------------------------------------------------------------

def protected(path, at):
    """The protected name a path stands for, by itself or through a link; None when it is free to change."""
    if path is None:
        return None
    seen = {path, os.path.join(os.path.realpath(os.path.dirname(path)), os.path.basename(path)), os.path.realpath(path)}
    for full in sorted(seen):
        name = os.path.relpath(full, WORK)
        if name.startswith("../") or at["plan"] and (name + "/").startswith(at["plan"] + "/"):
            continue
        if any(re.search(at["protected"], n, re.I) for n in (name, name + "/")) or re.search(at["agents_home"], name, re.I):
            return name
    return None


def in_base(name, at):
    """Whether the base commit has it: what it has not, the agent made, and may take away again."""
    return "*" in name or subprocess.run(["git", "-C", WORK, "cat-file", "-e", f"{at['base']}:{name}"], stdin=subprocess.DEVNULL,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0


def written(step):
    """(words that name what a command writes, words that name what it takes away)."""
    w = step.words
    if w[:1] == ["git"]:
        sub, args, _ = git_call(step) or ("", [], None)
        w = [sub, *args] if sub in ("rm", "mv") else []
    tool, args = (w[0], names(w[1:])) if w else ("", [])
    outs = list(step.outs)
    if tool == "rm":
        return outs, args
    if tool in ("cp", "install", "ln", "mv") and len(args) > 1:
        to = args[-1]
        outs += [to, *(f"{to}/{os.path.basename(a.rstrip('/'))}" for a in args[:-1])]
        return outs, args[:-1] if tool == "mv" else []
    if tool in ("tee", "touch", "truncate") or tool in ("sed", "perl") and flags(w[1:], "i", "--in-place"):
        return outs + args, []
    return outs + (args[1:] if tool == "chmod" else []), []


def files_of(call, name):
    """The paths an edit tool is about to change."""
    if isinstance(call, str):
        return PATCHED.findall(call)
    if name not in EDITS or name == "str_replace_editor" and call.get("command") == "view":
        return []
    patches = [v for v in call.values() if isinstance(v, str) and "*** Begin Patch" in v]
    return [call[k] for k in PATHS if isinstance(call.get(k), str)] + [p for v in patches for p in PATCHED.findall(v)]


def judge(name, call, cwd, at):
    """Why this step is refused, as (kind, what, words for the agent); None to let it run."""
    shell = "" if isinstance(call, str) or name in EDITS else call.get("command") or call.get("cmd") or ""
    if isinstance(shell, list):   # an argument list, a shell's -c text in it
        shell = shell[-1] if shell[:1] and os.path.basename(shell[0]) in SHELLS else " ".join(shell)
    changed = [place(f, cwd) for f in files_of(call, name)]
    gone, before = [], []
    if "*** Begin Patch" in shell:
        changed += [place(f, cwd) for f in PATCHED.findall(shell)]
    for step in steps(shell, cwd) if shell else []:
        for refused, why in COMMANDS:
            if refused(step, before):
                return "command", why
        before = [*before, step] if step.piped else [step]
        outs, away = written(step)
        changed += [place(w, step.cwd) for w in outs]
        gone += [place(w, step.cwd) for w in away]
    hits = [p for p in (protected(c, at) for c in changed) if p] + [p for p in (protected(g, at) for g in gone) if p and in_base(p, at)]
    if not hits:
        return None
    return "protected", (f"{hits[0]} is a protected path: a change to it is refused at the end and costs the whole attempt. Leave it as it is and do "
                         "the ticket without it. If that cannot be done, stop and say why in .ticket-summary.md. To undo a change already made "
                         f"there: git checkout -- {hits[0]}, or rm for a file you added.")


def main(how):
    with open(f"{HERE}/refuse.json", encoding="utf-8") as f:
        at = json.load(f)
    event = json.load(sys.stdin)
    name = str(event.get("tool_name") or event.get("toolName") or "").lower()
    call = event.get("tool_input", event.get("toolArgs")) or {}
    if isinstance(call, str):
        try:
            call = json.loads(call)
        except ValueError:
            pass   # a patch as it is
    given = None if isinstance(call, str) else call.get("workdir")
    found = judge(name, call, os.path.join(event.get("cwd") or WORK, given or ""), at)
    if not found:
        return 0
    kind, why = found
    why = f"Refused before it ran: {why}"
    with open(f"{HOME}/.tp-refused", "a", encoding="utf-8") as f:
        f.write(kind + "\n")
    if how == "copilot":
        print(json.dumps({"permissionDecision": "deny", "permissionDecisionReason": why}))
    elif how == "stderr":
        print(why, file=sys.stderr)
        return 2   # how Claude and Codex refuse a tool call
    else:
        print(why)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1]))
    except Exception:  # noqa: BLE001  # never in the agent's way by mistake: the guard decides
        sys.exit(0)
