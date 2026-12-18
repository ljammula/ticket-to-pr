#!/usr/bin/env python3
"""Cyclomatic complexity of the shell functions in this repo: a function has at most 25 decision points.

    python3 tests/complexity.py [file.sh...]     # default: every tracked *.sh

Bash parses each file itself (the file wrapped in a function, printed back by declare -f), so quoting,
heredocs and nesting come out regular; nothing in the file runs. A function's complexity is 1 plus its
if, elif, while, until, for, case branches, && and ||, outside quoted text and heredocs; a nested
function counts on its own. Code outside any function (a script's top level) is not held to the limit.
Prints each function over the limit and exits 1; exits 0 when there is none.
"""
import re
import subprocess
import sys

MAX = 25
WRAP = "__complexity_wrap__"
HEREDOC = re.compile(r"<<-?\s*\\?['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?")
DECISION = re.compile(r"(?:^\s*|[;&|({]\s*|\bthen\s+|\bdo\s+|\belse\s+|!\s+)(?:if|elif|while|until|for)\b|&&|\|\|", re.M)
FUNC = re.compile(r"^(\s*)(?:function )?(\S+) \(\) $")


def normalised(path):
    """The file as declare -f prints it, inside one wrapper function; heredoc bodies dropped."""
    with open(path, encoding="utf-8", errors="replace") as f:
        src = f.read()
    script = f"{WRAP}() {{\n{src}\n}}\ndeclare -f {WRAP}\n"
    out = subprocess.run(["bash", "-s"], input=script.encode(), capture_output=True)
    if out.returncode != 0:
        sys.exit(f"{path}: bash could not parse it: {out.stderr.decode(errors='replace').strip()}")
    return "\n".join(drop_heredocs(out.stdout.decode(errors="replace").splitlines()))


def drop_heredocs(lines):
    i = 0
    while i < len(lines):
        yield lines[i]
        word = HEREDOC.search(lines[i]) if "<<<" not in lines[i] else None
        i += 1
        if word:
            while i < len(lines) and lines[i].strip() != word.group(1):
                i += 1
            i += 1


def unquoted(text):
    """text with quoted literals emptied; code inside "$( ... )" is kept, as it runs."""
    out, stack, i = [], ["code"], 0
    while i < len(text):
        i = step(text, i, stack, out)
    return "".join(out)


def step(text, i, stack, out):
    """One character (or escape) of unquoted(); returns the next index."""
    c, mode = text[i], stack[-1]
    if mode == "single":
        if c == "'":
            stack.pop()
        out.append(c if c in "'\n" else "")
        return i + 1
    if c == "\\":
        out.append(text[i:i + 2] if mode != "double" else "")
        return i + 2
    if mode == "ansi":  # $'...'
        if c == "'":
            stack.pop()
        return i + 1
    if mode == "double":
        return step_double(text, i, stack, out)
    return step_code(text, i, stack, out)


def step_double(text, i, stack, out):
    c = text[i]
    if c == '"':
        stack.pop()
        out.append(c)
    elif text.startswith("$(", i) and not text.startswith("$((", i):
        stack.append(1)
        out.append("$(")
        return i + 2
    elif c == "\n":
        out.append(c)
    return i + 1


def step_code(text, i, stack, out):
    """Code at the top, or inside a "$( ... )", whose open parentheses are counted on the stack."""
    c = text[i]
    if text.startswith("$'", i):
        stack.append("ansi")
        return i + 2
    if c in "'\"":
        stack.append("single" if c == "'" else "double")
    elif stack[-1] != "code" and c in "()":
        stack[-1] += 1 if c == "(" else -1
        if stack[-1] == 0:
            stack.pop()
    out.append(c)
    return i + 1


def case_branch(line):
    """A case pattern line as declare -f prints it: "pattern)" alone on its line."""
    s = line.strip()
    return s.endswith(")") and "$(" not in s and s.count(")") > s.count("(") and not re.search(r"\b(if|then)\b", s)


def functions(path):
    """(complexity, name) of each function in the file; the top level is named <main>."""
    lines = unquoted(normalised(path)).split("\n")
    stack, found, cases = [], [], 0
    for i, line in enumerate(lines):
        m = FUNC.match(line)
        if m and i + 1 < len(lines) and lines[i + 1].strip() == "{":
            stack.append([m.group(2), len(m.group(1)), 1])
            continue
        if stack and re.fullmatch(r"\s*\};?.*", line) and len(line) - len(line.lstrip()) == stack[-1][1]:
            name, _, n = stack.pop()
            found.append((n, "<main>" if name == WRAP else name))
            continue
        s = line.strip()
        n = len(DECISION.findall(line))
        cases += bool(re.match(r"case\b", s)) - bool(re.match(r"esac\b", s))
        if cases > 0 and not s.startswith("esac") and case_branch(line):
            n += 1
        if stack:
            stack[-1][2] += n
    return found


def main(paths):
    paths = paths or subprocess.run(["git", "ls-files", "*.sh"], capture_output=True, text=True, check=True).stdout.split()
    over = [(n, p, name) for p in paths for n, name in functions(p) if n > MAX and name != "<main>"]
    for n, p, name in sorted(over, reverse=True):
        print(f"{p}: {name}: {n} decision points (at most {MAX}): split it by responsibility")
    return 1 if over else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
