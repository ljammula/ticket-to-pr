#!/usr/bin/env python3
"""Added code the ticket does not name, as lines for the top of the PR. No model, no network.

python3 -I -B unasked.py <repo> <base> <tree> <ticket file>

Reads git's objects only, never the work folder, and runs nothing of the change. A reader's aid, never
a refusal: it lists, in Python, Go and JavaScript or TypeScript files that are not tests,
  - lines that start a process, open a connection, run text as code or hold a web address;
  - new top-level names the ticket does not spell and no other code uses (in Python also new class
    attributes, and new entries of a list or dict the base had);
  - code that runs when the file is loaded.
Python is read by its syntax tree. Go and JavaScript are read by pattern, with comments and strings
blanked, so an odd file can fool it. It always says what it read, and what it cannot see.
"""
import ast
import io
import re
import signal
import subprocess
import sys
import tokenize

SECONDS = 60          # for the whole run
MAX_BYTES = 1_000_000  # a bigger file is not read
MAX_SHOWN = 8
MAX_SEARCH = 200      # files read to see whether a name is used
LANGS = (("py", "Python", r"\.pyi?$"), ("go", "Go", r"\.go$"), ("js", "JavaScript or TypeScript", r"\.[cm]?[jt]sx?$"))
GLOBS = {"py": ["*.py", "*.pyi"], "go": ["*.go"], "js": ["*.js", "*.jsx", "*.ts", "*.tsx", "*.[cm]js", "*.[cm]ts"]}
# Tests and what they lean on, as local/lib/guard.sh names them on the PR.
TESTS = re.compile(r"(^|/)(tests?|specs?|__tests__|testdata|testutils?|testhelpers?|__snapshots__|fixtures?|golden)/"
                   r"|_test\.go$|(^|/)(test_[^/]*|[^/]*_test|conftest)\.py$|\.(test|spec|test-d)\.[cm]?[jt]sx?$")
WORD = re.compile(r"\w+")

# What a line can do to the machine it runs on: (what it does, pattern on code without comments and strings).
REACH = {
    "py": (("starts a process", r"\bsubprocess\b|\bos\s*\.\s*(system|popen|exec\w*|spawn\w*|posix_spawn\w*|fork)\b|\bcreate_subprocess_\w+|\bpty\s*\.\s*spawn\b"),
           ("opens a connection", r"\bsocket\b|\burlopen\b|\burlretrieve\b|\b(requests|httpx|aiohttp|urllib3|paramiko|ftplib|smtplib|telnetlib|websockets?)\s*\.|\bhttp\s*\.\s*client\b"),
           ("runs text as code", r"(?<![\w.])(eval|exec|compile|__import__)\s*\(|\bimportlib\s*\.\s*(import_module|util)|\b(pickle|marshal|dill)\s*\.\s*loads?\b|\bctypes\b")),
    "go": (("starts a process", r"\bexec\s*\.\s*Command\w*|\bos\s*\.\s*StartProcess\b|\bsyscall\s*\.\s*(Exec|ForkExec)\b"),
           ("opens a connection", r"\bnet\s*\.\s*(Dial\w*|Listen\w*)\b|\bhttp\s*\.\s*(Get|Post|PostForm|Head|NewRequest\w*|DefaultClient|ListenAndServe\w*)\b|\btls\s*\.\s*Dial\w*"),
           ("runs text as code", r"\bplugin\s*\.\s*Open\b|//go:linkname")),
    "js": (("starts a process", r"\bchild_process\b|\b(execSync|execFile|execFileSync|spawnSync|spawn|fork)\s*\(|\bBun\s*\.\s*spawn|\bDeno\s*\.\s*(run|Command)\b"),
           ("opens a connection", r"(?<![\w.])fetch\s*\(|\b(window|globalThis|self)\s*\.\s*fetch\b|\baxios\b|\bXMLHttpRequest\b|\bnew\s+(WebSocket|EventSource)\b|\bsendBeacon\b|\bhttps?\s*\.\s*(request|get)\b|\bnet\s*\.\s*(connect|createConnection)\b"),
           ("runs text as code", r"(?<![\w.])eval\s*\(|\bnew\s+Function\b|\bvm\s*\.\s*run\w+|\bdangerouslySetInnerHTML\b")),
}
# Modules whose name sits in a string (require("child_process")), read with the strings in place.
REACH_MODULES = re.compile(r"""(?:from|require\s*\(|import\s*\(?)\s*['"](?:node:)?(child_process|net|tls|dgram|vm)['"]""")
HOST = re.compile(r"\b(?:https?|wss?|ftp)://([\w.-]+|\[[0-9a-fA-F:]+\])")
PLAIN_HOSTS = re.compile(r"^(localhost|127\.0\.0\.1|0\.0\.0\.0|(.*\.)?example\.(com|org|net)|(www\.)?w3\.org|.*\.(example|test|invalid|localhost))$")


class Unreadable(Exception):
    """The file cannot be read as its language; the PR says so."""


def git(repo, *args, ok=(0,)):
    out = subprocess.run(["git", "-C", repo, "-c", "core.quotePath=false", *args], capture_output=True, check=False)
    if out.returncode not in ok:
        raise RuntimeError(f"git {args[0]} failed")
    return out.stdout


def text_at(repo, rev, path):
    data = git(repo, "cat-file", "blob", f"{rev}:{path}")
    if len(data) > MAX_BYTES:
        raise Unreadable("too big")
    try:
        return data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    except UnicodeDecodeError as err:
        raise Unreadable("not UTF-8") from err


def lang_of(path):
    return next((key for key, _, pattern in LANGS if re.search(pattern, path)), None)


def changes(repo, base, tree):
    """The files added or changed: [(status, path)]; a renamed file is a deleted one and an added one."""
    raw = git(repo, "diff-tree", "-r", "-z", "--no-renames", "--name-status", base, tree).decode("utf-8", "surrogateescape")
    parts = raw.split("\0")[:-1]
    return list(zip(parts[::2], parts[1::2]))


class Name:
    """A new top-level name (or class attribute, or list or dict entry) and the lines that define it."""

    def __init__(self, path, name, first, last, kind="", shown=None):
        self.path, self.name, self.first, self.last, self.kind = path, name, first, last, kind
        self.shown = shown or name
        self.used_by = ""


# --- Python -------------------------------------------------------------------------------------------

def py_tree(text):
    try:
        return ast.parse(text)
    except (SyntaxError, ValueError, RecursionError, MemoryError) as err:
        raise Unreadable("this Python cannot parse it") from err


def start(node):
    return min([node.lineno, *(d.lineno for d in getattr(node, "decorator_list", []))])


def py_targets(node):
    """The plain names a statement binds: x = ..., x, y = ..., x: T = ..., type X = ..."""
    targets = node.targets if isinstance(node, ast.Assign) else [getattr(node, "target", None) or getattr(node, "name", None)]
    return [n.id for t in targets if isinstance(t, ast.AST) for n in ast.walk(t)
            if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)]


def is_main_guard(node):
    names = {n.id for n in ast.walk(node.test) if isinstance(n, ast.Name)}
    return bool(names & {"__name__", "TYPE_CHECKING"})


def flat(body):
    """Module statements, those inside a top-level if, try, with or loop too, but not under the main guard."""
    for node in body:
        if isinstance(node, ast.If) and is_main_guard(node):
            yield from flat(node.orelse)
            continue
        inner = [getattr(node, part, []) for part in ("body", "orelse", "finalbody")]
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            yield node
            continue
        yield node
        for part in inner:
            yield from flat(part)
        for handler in [*getattr(node, "handlers", []), *getattr(node, "cases", [])]:
            yield from flat(handler.body)


def entries(value):
    """The constant entries of a literal list, set, tuple or dict: {text: line}."""
    if isinstance(value, ast.Dict):
        items = value.keys
    elif isinstance(value, (ast.List, ast.Set, ast.Tuple)):
        items = value.elts
    else:
        return None
    return {i.value: i.lineno for i in items if isinstance(i, ast.Constant) and isinstance(i.value, str)}


class PyFile:
    def __init__(self, text):
        self.names, self.attrs, self.lists, self.loads = {}, {}, {}, []
        for node in flat(py_tree(text).body):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                self.names.setdefault(node.name, (start(node), node.end_lineno))
                if isinstance(node, ast.ClassDef):
                    self.class_attrs(node)
            elif isinstance(node, (ast.Assign, ast.AnnAssign)) or type(node).__name__ == "TypeAlias":
                self.assign(node)
            elif isinstance(node, (ast.AugAssign, ast.Delete, ast.Assert, ast.Raise)) \
                    or (isinstance(node, ast.Expr) and not isinstance(node.value, ast.Constant)):
                self.loads.append((ast.dump(node), node.lineno, node))

    def assign(self, node):
        for name in py_targets(node):
            self.names.setdefault(name, (node.lineno, node.end_lineno))
            found = entries(node.value) if name != "__all__" else None
            if found is not None:
                self.lists[name] = found
        if any(isinstance(t, (ast.Attribute, ast.Subscript)) for t in getattr(node, "targets", [])):
            self.loads.append((ast.dump(node), node.lineno, node))

    def class_attrs(self, node):
        for item in node.body:
            if isinstance(item, (ast.Assign, ast.AnnAssign)):
                for name in py_targets(item):
                    self.attrs[(node.name, name)] = (item.lineno, item.end_lineno)


def docstring_lines(tree):
    lines = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
            lines.update(range(node.lineno, node.end_lineno + 1))
    return lines


def py_uses(text, words):
    """{word: [line]} where code reads one of the words; an import, __all__ or a string does not."""
    found = {}
    for node in ast.walk(py_tree(text)):
        name = None
        if isinstance(node, ast.Name) and not isinstance(node.ctx, ast.Store):
            name = node.id
        elif isinstance(node, ast.Attribute):
            name = node.attr
        elif isinstance(node, ast.keyword):
            name = node.arg
        elif isinstance(node, ast.alias) and node.asname and node.asname != node.name:
            name = node.name.rpartition(".")[2]
        if name in words:
            found.setdefault(name, []).append(getattr(node, "lineno", 0) or 0)
    return found


# --- Go and JavaScript: comments and strings blanked, then patterns ---------------------------------------

def blank(text, lang, strings=True):
    """The text with comments (and strings) as spaces, line for line; a template's ${...} stays code."""
    out, i, n = [], 0, len(text)
    depth, nest = 0, []          # brace depth, and the depth at each open ${
    last = ""                    # the last code character that is not a space: is a / a division?

    def hide(chunk):
        out.append(re.sub(r"[^\n]", " ", chunk))

    def quoted(pos, quote):
        """The end of a string or template from pos; a template stops at ${ too."""
        while pos < n:
            if text[pos] == "\\" and not (lang == "go" and quote == "`"):
                pos += 2
            elif text[pos] == quote:
                return pos + 1, False
            elif text[pos] == "\n" and quote != "`":
                return pos, False
            elif lang == "js" and quote == "`" and text.startswith("${", pos):
                return pos + 2, True
            else:
                pos += 1
        return n, False

    while i < n:
        c = text[i]
        if text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end < 0 else end
            # Go's directives are comments that act.
            if text.startswith("//go:linkname", i):
                out.append(text[i:end])
            else:
                hide(text[i:end])
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            end = n if end < 0 else end + 2
            hide(text[i:end])
        elif c in "\"'`" or (c == "}" and nest and nest[-1] == depth):
            if c == "}":
                nest.pop()
                end, opened = quoted(i + 1, "`")
            else:
                end, opened = quoted(i + 1, c)
            if strings:
                out.append(c if c != "}" else " ")
                hide(text[i + 1:end])
            else:
                out.append(text[i:end])
            if opened:
                nest.append(depth)
            last = "(" if opened else '"'
        elif c == "/" and lang == "js" and (last in "(,=:[!&|?{};+-*%~^<>" or re.search(r"\b(return|typeof|case|in|of)\s*$", text[max(0, i - 12):i])):
            end = re.compile(r"/(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n\[])+/").match(text, i)
            end = end.end() if end else i + 1
            hide(text[i:end])
            last = '"'
        else:
            end = i + 1
            depth += (c == "{") - (c == "}")
            out.append(c)
            last = c if not c.isspace() else last
        i = end
    return "".join(out)


JS_TOP = re.compile(r"(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:abstract\s+)?(?:async\s+)?"
                    r"(?:function\s*\*?|class|const\s+enum|const|let|var|interface|type|enum|namespace)\s+([A-Za-z_$][\w$]*)")
JS_EXPORT = re.compile(r"(?:module\s*\.\s*)?exports\s*\.\s*([A-Za-z_$][\w$]*)\s*=[^=]")
JS_LOAD = re.compile(r"(?!(?:export|import|function|class|return|require)\b)(?:(?:await|void|new)\s+|[!(+;]+\s*)*[A-Za-z_$][\w$]*(?:\s*\??\.\s*[\w$]+)*\s*\(|(?:try|for|while|do)\b"
                     r"|\(\s*(?:async\b|function\b|\()|(?!(?:module|exports)\b)[A-Za-z_$][\w$]*(?:\s*\.\s*[\w$]+|\s*\[[^\]]*\])+\s*=[^=]")
GO_TOP = re.compile(r"(?:func|type|var|const)\s+([A-Za-z_]\w*)")
GO_LOAD = re.compile(r"func\s+init\s*\(|var\s+_(?:\s+[\w.*\[\]]+)?\s*=\s*[\w.]+\s*\(")
GO_IN_GROUP = re.compile(r"\s*([A-Za-z_]\w*)\b(?!\s*[.(])")


class TextFile:
    def __init__(self, text, lang):
        self.names, self.attrs, self.lists, self.loads = {}, {}, {}, []
        code = blank(text, lang).split("\n")
        raw = text.split("\n")
        level, group, last = 0, False, None
        for number, line in enumerate(code, 1):
            at_top = level <= 0
            if at_top and line[:1].strip():
                last = self.statement(line, raw[number - 1], number, lang)
                group = lang == "go" and bool(re.match(r"(var|const|type)\s*\(", line))
            elif lang == "go" and group and level == 1:
                hit = GO_IN_GROUP.match(line)
                if hit and hit.group(1) != "_":
                    self.names.setdefault(hit.group(1), (number, number))
                    last = hit.group(1)
            level += len(re.findall(r"[({\[]", line)) - len(re.findall(r"[)}\]]", line))
            if last and last in self.names and line.strip():
                self.names[last] = (self.names[last][0], number)
            level = max(0, level)

    def statement(self, line, raw, number, lang):
        load = GO_LOAD.match(line) if lang == "go" else JS_LOAD.match(line)
        if load and not re.match(r"if\s*\(\s*require\s*\.\s*main|(if|switch|function)\b", line):
            self.loads.append((" ".join(raw.split()), number, None))
            return None
        hit = GO_TOP.match(line) if lang == "go" else JS_TOP.match(line) or JS_EXPORT.match(line)
        if not hit or hit.group(1) in ("_", "main", "init"):
            return None
        self.names.setdefault(hit.group(1), (number, number))
        return hit.group(1)


JS_NOT_USE = re.compile(r"\bexport\s*(?:type\s*)?\{[^}]*\}|\bmodule\s*\.\s*exports\s*=\s*\{[\w\s,$]*\}|\bimport\b(?:(?!\bas\b)[^;(])*?\bfrom\b|(?:module\s*\.\s*)?exports\s*\.\s*[\w$]+\s*=")


def text_uses(text, lang, words):
    code = blank(text, lang)
    if lang == "js":
        code = JS_NOT_USE.sub(lambda m: re.sub(r"[^\n]", " ", m.group()), code)
    found = {}
    for number, line in enumerate(code.split("\n"), 1):
        for word in set(re.findall(r"[\w$]+", line)) & words:
            found.setdefault(word, []).append(number)
    return found


# --- the check -------------------------------------------------------------------------------------------

def parse(text, lang):
    return PyFile(text) if lang == "py" else TextFile(text, lang)


def uses(text, lang, words):
    return py_uses(text, words) if lang == "py" else text_uses(text, lang, words)


class Check:
    def __init__(self, repo, base, tree, ticket):
        self.repo, self.base, self.tree = repo, base, tree
        self.ticket = ticket
        self.words = set(WORD.findall(ticket)) | set(re.findall(r"[\w$]+", ticket))
        self.read, self.unread, self.others = {}, [], []
        self.reach, self.names, self.loads = [], [], []
        self.old = {"names": {}, "loads": {}, "lines": {}}   # what the changed files held in the base, by language

    def run(self):
        todo = []
        for status, path in changes(self.repo, self.base, self.tree):
            lang = lang_of(path)
            if lang and not TESTS.search(path) and status != "A":
                self.remember(path, lang)
            if status == "D":
                continue
            if TESTS.search(path):
                continue
            if lang:
                todo.append((status, path, lang))
            else:
                self.others.append(path)
        for status, path, lang in todo:
            try:
                self.file(status, path, lang)
                self.read[lang] = self.read.get(lang, 0) + 1
            except Unreadable:
                self.unread.append(path)
        self.drop_used()

    def remember(self, path, lang):
        """What a changed or deleted file held: code moved from it is not new."""
        try:
            text = text_at(self.repo, self.base, path)
            self.old["lines"].setdefault(lang, set()).update(" ".join(x.split()) for x in text.split("\n"))
            was = parse(text, lang)
        except (Unreadable, RuntimeError):
            return
        self.old["names"].setdefault(lang, set()).update(was.names)
        self.old["loads"].setdefault(lang, set()).update(key for key, _, _ in was.loads)

    def file(self, status, path, lang):
        text = text_at(self.repo, self.tree, path)
        now = parse(text, lang)
        was = None
        if status != "A":
            try:
                was = parse(text_at(self.repo, self.base, path), lang)
            except Unreadable:
                was = None
        old_names = self.old["names"].get(lang, set())
        for name, (first, last) in now.names.items():
            if name not in old_names and name not in self.words and name != "__all__":
                self.names.append(Name(path, name, first, last))
        if was:
            self.members(path, was, now)
        self.on_load(path, lang, now)
        self.reaches(path, lang, text)

    def members(self, path, was, now):
        for (cls, name), (first, last) in now.attrs.items():
            if cls in was.names and (cls, name) not in was.attrs and name not in self.words:
                self.names.append(Name(path, name, first, last, "attribute", f"{cls}.{name}"))
        for name, found in now.lists.items():
            for entry, line in found.items():
                if name in was.lists and entry not in was.lists[name] and entry.lower() not in self.ticket.lower():
                    self.names.append(Name(path, entry, line, line, "entry", name))

    def on_load(self, path, lang, now):
        old = self.old["loads"].get(lang, set())
        fresh = []
        for key, line, node in now.loads:
            called = getattr(getattr(node, "value", None), "func", None)
            called = getattr(called, "attr", None) or getattr(called, "id", None)
            if key not in old and called not in self.words:
                fresh.append(line)
        if fresh:
            self.loads.append((path, fresh))

    def reaches(self, path, lang, text):
        old = self.old["lines"].get(lang, set())
        if lang == "py":
            code, plain = py_code(text)
        else:
            code, plain = blank(text, lang).split("\n"), blank(text, lang, strings=False).split("\n")
        for number, (line, full, raw) in enumerate(zip(code, plain, text.split("\n")), 1):
            if " ".join(raw.split()) in old:
                continue
            for what, pattern in REACH[lang]:
                hit = re.search(pattern, line)
                if hit and not re.match(r"\s*(import|from)\b", line if lang == "py" else ""):
                    self.reach.append((path, number, what, hit.group().strip(" (")))
            hit = REACH_MODULES.search(full) if lang == "js" else None
            if hit:
                self.reach.append((path, number, "loads the module", hit.group(1)))
            for host in HOST.findall(full):
                if not PLAIN_HOSTS.match(host.lower()) and host.lower() not in self.ticket.lower():
                    self.reach.append((path, number, "holds the web address", host))

    def drop_used(self):
        """Drop each new name that code uses, unless only other unused new code uses it."""
        where = {}
        for lang, _, _ in LANGS:
            mine = {n.name for n in self.names if n.kind != "entry" and lang_of(n.path) == lang}
            if mine:
                self.search(lang, mine, where)
        left = [n for n in self.names if n.kind != "entry"]
        while True:
            keep = []
            for n in left:
                found = [(p, line) for p, line in where.get((lang_of(n.path), n.name), [])
                         if not any(p == m.path and m.first <= line <= m.last for m in left)]
                n.used_by = "tests" if found and all(TESTS.search(p) for p, _ in found) else "code" if found else ""
                if n.used_by != "code":
                    keep.append(n)
            if len(keep) == len(left):
                break
            left = keep
        self.names = [n for n in self.names if n in left or n.kind == "entry"]

    def search(self, lang, words, where):
        """Where the tree's code reads the words. A file nobody can read counts as reading them all."""
        args = [a for w in sorted(words) for a in ("-e", w)]
        out = git(self.repo, "grep", "-l", "-z", "-F", "-w", "-I", "--no-textconv", *args, self.tree, "--", *GLOBS[lang], ok=(0, 1))
        files = [f.split(":", 1)[1] for f in out.decode("utf-8", "surrogateescape").split("\0") if f]
        changed = {n.path for n in self.names}
        files.sort(key=lambda f: (f not in changed, f))
        for path in files[:MAX_SEARCH]:
            try:
                found = uses(text_at(self.repo, self.tree, path), lang, words)
            except Unreadable:
                continue
            for word, lines in found.items():
                where.setdefault((lang, word), []).extend((path, line) for line in lines)

    # --- what the PR says ---

    def lines(self):
        out = []
        for path, number, what, hit in dict.fromkeys(self.reach):
            out.append(f"{span(path)} line {number} {what}: {span(hit)}")
        for n in self.names:
            if n.kind == "entry":
                out.append(f"{span(n.path)} line {n.first} adds {span(n.name)} to {span(n.shown)}")
            else:
                who = "only tests use" if n.used_by == "tests" else "no other code uses"
                out.append(f"{span(n.path)} line {n.first} adds {span(n.shown)}, which {who}")
        for path, numbers in self.loads:
            more = f" and {len(numbers) - 1} more" if len(numbers) > 1 else ""
            out.append(f"{span(path)} line {numbers[0]}{more}: runs when the file is loaded")
        return out

    def scope(self):
        read = [f"{self.read[key]} {label}" for key, label, _ in LANGS if key in self.read]
        text = "Read: " + (", ".join(read) + " file(s)" if read else "no file")
        skipped = [*self.unread, *self.others]
        if skipped:
            ends = sorted({ending(p) for p in skipped})
            text += f"; not read: {len(skipped)} other file(s) ({', '.join(ends[:6])}{', ...' if len(ends) > 6 else ''})"
        return text + ". It does not see tests, or extra code inside the ticket's own functions."


def py_code(text):
    """Python's lines without comments and strings, and without comments and docstrings only."""
    rows = text.split("\n")
    code, plain = [list(r) for r in rows], [list(r) for r in rows]
    docs = docstring_lines(py_tree(text))

    def wipe(grid, token):
        (r1, c1), (r2, c2) = token.start, token.end
        for r in range(r1, r2 + 1):
            row = grid[r - 1] if r <= len(grid) else []
            for c in range(c1 if r == r1 else 0, min(c2 if r == r2 else len(row), len(row))):
                row[c] = " "
    try:
        for token in tokenize.generate_tokens(io.StringIO(text).readline):
            if token.type == tokenize.COMMENT:
                wipe(code, token)
                wipe(plain, token)
            elif token.type == tokenize.STRING or tokenize.tok_name[token.type] == "FSTRING_MIDDLE":
                wipe(code, token)
                if token.start[0] in docs and token.end[0] in docs:
                    wipe(plain, token)
    except (tokenize.TokenError, SyntaxError) as err:
        raise Unreadable("this Python cannot read it") from err
    return ["".join(r) for r in code], ["".join(r) for r in plain]


def ending(path):
    name = path.rpartition("/")[2]
    dot = name.rfind(".")
    return span(name[dot:] if dot > 0 else name)


def span(text):
    """Text of the change's as inline code: one line, plain letters, no fence it can close."""
    text = "".join(c if " " <= c <= "~" else "?" if "\ud800" <= c <= "\udfff" else c.encode("unicode_escape").decode() for c in text)
    text = text if len(text) <= 120 else text[:117] + "..."
    fence = "`" * (max([0, *(len(run) for run in re.findall("`+", text))]) + 1)
    return f"{fence} {text} {fence}"


def report(check):
    lines = check.lines()
    if not lines:
        return ["**Not in the ticket?** Nothing stood out to a check by name (no proof). " + check.scope()]
    shown = lines[:MAX_SHOWN]
    out = [f"**Not in the ticket?** {len(lines)} thing(s) to look at. A check by name, not an AI: often fine, no verdict."]
    out += [f"- {line}" for line in shown]
    if len(lines) > len(shown):
        out.append(f"- and {len(lines) - len(shown)} more: read the whole diff")
    return [*out, "", check.scope()]


def too_slow(_signum, _frame):
    raise TimeoutError


def main(repo, base, tree, ticket_file):
    sys.setrecursionlimit(3000)
    signal.signal(signal.SIGALRM, too_slow)
    signal.alarm(SECONDS)
    with open(ticket_file, encoding="utf-8", errors="replace") as f:
        check = Check(repo, base, tree, f.read())
    check.run()
    print("\n".join(report(check)))


if __name__ == "__main__":
    main(*sys.argv[1:])
