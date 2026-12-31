#!/usr/bin/env python3
"""Added code the ticket does not name, as lines for the top of the PR. No model, no network.

python3 -I -B unasked.py <repo> <base> <tree> <ticket file>

Reads git's objects only, never the work folder, and runs nothing of the change. A reader's aid, never
a refusal: it lists, in Python, Go and JavaScript or TypeScript files that are not tests,
  - code that starts a process, opens a connection or runs text as code, by the usual modules, and web
    addresses the ticket does not have;
  - new top-level names, and new methods (in Python attributes too) of a class the base had, that the ticket
    does not spell and no other code uses, and in Python new entries of a list or dict the base had;
  - code that runs when the file is loaded.
Python is read by its syntax tree. Go and JavaScript are read by pattern, with comments and strings
blanked, so odd code can hide from it; a file whose brackets do not add up counts as not read. The PR
always says what was read. It goes by names: code that means to hide can, inside the ticket's own
functions, behind a name something uses, or behind an import.
"""
import ast
import collections
import re
import signal
import subprocess
import sys

SECONDS = 60          # for the whole run
MAX_BYTES = 1_000_000  # a bigger file is not read
MAX_SHOWN = 8
MAX_NAMED = 5         # files it could not read, by name
MAX_SEARCH = 200      # files read to see whether a name is used
MAX_NAME = 200        # a longer name is listed without a search
LANGS = (("py", "Python", r"\.pyi?$"), ("go", "Go", r"\.go$"), ("js", "JavaScript or TypeScript", r"\.[cm]?[jt]sx?$"))
GLOBS = {"py": ["*.py", "*.pyi"], "go": ["*.go"], "js": ["*.js", "*.jsx", "*.ts", "*.tsx", "*.[cm]js", "*.[cm]ts"]}
# Tests and what they lean on, as local/lib/guard.sh names them on the PR.
TESTS = re.compile(r"(^|/)(tests?|specs?|__tests__|testdata|testutils?|testhelpers?|__snapshots__|fixtures?|golden)/"
                   r"|_test\.go$|(^|/)(test_[^/]*|[^/]*_test|conftest)\.py$|\.(test|spec|test-d)\.[cm]?[jt]sx?$")
PROCESS, CONNECT, TEXT = "starts a process", "opens a connection", "runs text as code"
# What a dotted Python name can do to the machine it runs on.
PY_REACH = ((PROCESS, r"(subprocess|pty|pexpect|sh)(\.|$)|os\.(system|popen|exec\w*|spawn\w*|posix_spawn\w*|fork\w*)$|asyncio\.create_subprocess_\w+$"),
            (CONNECT, r"(socket|requests|httpx|aiohttp|urllib3|urllib\.request|http\.client|paramiko|ftplib|smtplib|telnetlib|websockets?|xmlrpc)(\.|$)|asyncio\.open_\w*connection$"),
            (TEXT, r"(builtins\.)?(eval|exec|compile|__import__)$|(runpy|pickle|marshal|dill|ctypes|cffi|code)(\.|$)|importlib(\.import_module|\.util\b.*|\.machinery\b.*)?$"))
# Go: import path, what a use of it does, and which of its names do that.
GO_REACH = {"os/exec": (PROCESS, r"\w+"), "os": (PROCESS, r"StartProcess"), "syscall": (PROCESS, r"Exec|ForkExec|StartProcess"),
            "golang.org/x/sys/unix": (PROCESS, r"Exec"), "plugin": (TEXT, r"\w+"), "net": (CONNECT, r"Dial\w*|Listen\w*"),
            "net/http": (CONNECT, r"Get|Post|PostForm|Head|NewRequest\w*|DefaultClient|ListenAndServe\w*"),
            "crypto/tls": (CONNECT, r"Dial\w*"), "net/smtp": (CONNECT, r"\w+"), "net/rpc": (CONNECT, r"\w+")}
JS_MODULES = {"child_process": PROCESS, "worker_threads": PROCESS, "execa": PROCESS, "vm": TEXT, "net": CONNECT, "tls": CONNECT, "dgram": CONNECT,
              "http": CONNECT, "https": CONNECT, "http2": CONNECT, "axios": CONNECT, "undici": CONNECT, "node-fetch": CONNECT, "got": CONNECT, "ws": CONNECT}
# Names in these that only tell what went wrong or how to plug in.
HARMLESS = re.compile(r"(?:Error|Exception|Timeout|Expired|Warning|\.PIPE|\.DEVNULL|\.STDOUT|\.exceptions)$")
# Names that a language or framework calls by itself: never listed as unused.
FRAMEWORK = {"py": re.compile(r"__\w+__$|Migration$"),
             "go": re.compile(r"(Len|Less|Swap|Push|Pop|String|GoString|Error|Unwrap|Is|As|Format|ServeHTTP|(Unm|M)arshal(JSON|Text|YAML|Binary)|Scan|Value|Read|Write|Close)$"),
             "js": re.compile(r"(ng[A-Z]\w+|render|component(Did|Will)\w+|shouldComponentUpdate|getDerivedStateFrom\w+|toString|toJSON|valueOf)$")}
PY_MIGRATIONS = re.compile(r"(^|/)(versions|migrations)/")
PY_MIGRATION_NAME = re.compile(r"((down_)?revision|branch_labels|depends_on|upgrade|downgrade)$")   # Alembic's
JS_ROUTES = re.compile(r"(^|/)(app|pages|routes)/")
JS_ROUTE_NAME = re.compile(r"(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS|metadata|viewport|revalidate|dynamic|runtime|loader|action|meta|links|generate(StaticParams|Metadata)|get(ServerSide|Static)(Props|Paths))$")
JS_REACH = ((PROCESS, r"\bBun\s*\.\s*spawn\w*|\bDeno\s*\.\s*(?:run|Command)\b|\bnew\s+Worker\b"),
            (CONNECT, r"(?<![\w$.])fetch\s*\(|\b(?:window|globalThis|self|global)\s*\.\s*fetch\b|\bXMLHttpRequest\b|\bnew\s+(?:WebSocket|EventSource)\b|\bsendBeacon\b"),
            (TEXT, r"(?<![\w$.])eval\s*\(|\b(?:window|globalThis|self|global)\s*\.\s*eval\b|\bnew\s+Function\b|(?<![\w$.])Function\s*\(|\bdangerouslySetInnerHTML\b"))
HOST = re.compile(r"\b(?:https?|wss?|ftp)://([^\s/?#\"'`<>\\]+)", re.I)
PLAIN_HOSTS = re.compile(r"^(localhost|127\.0\.0\.1|0\.0\.0\.0|(.*\.)?example\.(com|org|net)|(www\.)?w3\.org|.*\.(example|test|invalid|localhost))$")
Load = collections.namedtuple("Load", "key line called route", defaults=[""])     # code that runs when the file is loaded
Reach = collections.namedtuple("Reach", "key line what hit")  # code that reaches out of the program


class Unreadable(Exception):
    """The file cannot be read as its language; the PR says so."""


def git(repo, *args, ok=(0,)):
    out = subprocess.run(["git", "-C", repo, "-c", "core.quotePath=false", "-c", "color.ui=false", *args], capture_output=True, check=False)
    if out.returncode not in ok:
        raise RuntimeError(f"git {args[0]} failed")
    return out.stdout


def text_at(repo, rev, path):
    data = git(repo, "cat-file", "blob", f"{rev}:{path}")
    if len(data) > MAX_BYTES:
        raise Unreadable("too big")
    try:
        text = data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    except UnicodeDecodeError as err:
        raise Unreadable("not UTF-8") from err
    if lang_of(path) == "js":     # these end a line there, and a comment with it
        text = text.replace("\u2028", "\n").replace("\u2029", "\n")
    elif lang_of(path) == "py":   # Python would read other code than this does
        for line in text.split("\n")[:2]:
            coding = re.match(r"[ \t\f]*#.*?coding[:=][ \t]*([-\w.]+)", line)
            if coding and coding.group(1).lower().replace("_", "-") not in ("utf-8", "utf8", "ascii", "us-ascii"):
                raise Unreadable("another encoding")
    return text


def lang_of(path):
    return next((key for key, _, pattern in LANGS if re.search(pattern, path)), None)


def changes(repo, base, tree):
    """The files changed: [(status, path)]; a renamed file is a deleted one and an added one."""
    raw = git(repo, "diff-tree", "-r", "-z", "--no-renames", "--name-status", base, tree).decode("utf-8", "surrogateescape")
    parts = raw.split("\0")[:-1]
    return list(zip(parts[::2], parts[1::2]))


def hosts(text):
    """The hosts of the web addresses in a text, as a browser reads them: after any user@, without the port."""
    for found in HOST.findall(text):
        host = found.rpartition("@")[2]
        host = host if host.startswith("[") else host.partition(":")[0]
        host = host.rstrip(".,;:)!*_").lower()
        if host and not PLAIN_HOSTS.match(host):
            yield host


class Name:
    """A new name (or an entry of a list or dict that was there) and the lines that define it."""

    def __init__(self, path, name, lines, kind="name", shown=None):
        self.path, self.name, self.kind = path, name, kind
        self.first, self.last = lines
        self.shown = shown or name
        self.used_by = ""


class Source:
    """What a file defines, does on load and reaches: PyFile, GoFile and JsFile fill it."""

    def __init__(self):
        self.names = {}      # top-level name: (first line, last line)
        self.members = {}    # (class, method or attribute): (first line, last line)
        self.entries = {}    # name of a literal list or dict: {entry: line}
        self.values = {}     # name: (line, what setting it calls, its decorators and defaults too)
        self.loads = []
        self.reach = []
        self.routes = {}     # name: the web path its decorator gives it


# --- Python -------------------------------------------------------------------------------------------

DEFS = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)


def py_tree(text):
    try:
        return ast.parse(text)
    except (SyntaxError, ValueError, RecursionError, MemoryError) as err:
        raise Unreadable("this Python cannot parse it") from err


def dotted(node):
    """a.b.c for a chain of names, else nothing."""
    parts = []
    while isinstance(node, ast.Attribute):
        parts.append(node.attr)
        node = node.value
    return ".".join([node.id, *reversed(parts)]) if isinstance(node, ast.Name) else ""


def py_imports(tree):
    """{name in the file: what it is, dotted}, and the lines that import."""
    bound, lines = {}, []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                bound[a.asname or a.name.partition(".")[0]] = a.name if a.asname else a.name.partition(".")[0]
                lines.append((a.name, node.lineno))
        elif isinstance(node, ast.ImportFrom):
            for a in node.names:
                full = f"{node.module or ''}.{a.name}".lstrip(".") if not node.level else f".{node.module or ''}.{a.name}"
                bound[a.asname or a.name] = full
                lines.append((full, node.lineno))
    return bound, lines


def called(*nodes):
    """What evaluating the nodes calls, by name ("" for a call of no plain name): a lambda's body does not run."""
    found, todo = set(), [n for n in nodes if n is not None]
    while todo:
        node = todo.pop()
        if isinstance(node, ast.Call):
            found.add(dotted(node.func))
        if not isinstance(node, ast.Lambda):
            todo.extend(ast.iter_child_nodes(node))
    return found


def py_targets(node):
    targets = node.targets if isinstance(node, ast.Assign) else [getattr(node, "target", None) or getattr(node, "name", None)]
    return [n.id for t in targets if isinstance(t, ast.AST) for n in ast.walk(t)
            if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Store)]


def is_main_guard(test):
    if dotted(test).rpartition(".")[2] == "TYPE_CHECKING":
        return True
    if not (isinstance(test, ast.Compare) and len(test.ops) == 1 and isinstance(test.ops[0], ast.Eq)):
        return False
    sides = [test.left, test.comparators[0]]
    return sorted(dotted(s) or getattr(s, "value", "") if isinstance(s, (ast.Name, ast.Constant)) else "" for s in sides if s) == ["__main__", "__name__"]


def route_of(node):
    """The web path a call like app.get("/items") registers, else nothing."""
    first = node.args[0] if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.args else None
    return first.value if isinstance(first, ast.Constant) and isinstance(first.value, str) and len(first.value) > 1 and first.value[0] == "/" else ""


def dump(*nodes):
    return "|".join(ast.dump(n) for n in nodes if n is not None)


class PyFile(Source):
    def __init__(self, text):
        super().__init__()
        self.text = text
        tree = py_tree(text)
        try:
            self.body(tree.body)
            self.reaches(tree)
        except RecursionError as err:
            raise Unreadable("too deep") from err

    def body(self, body, cls=""):
        for node in body:
            if isinstance(node, DEFS):
                self.define(node, cls)
            elif isinstance(node, (ast.Assign, ast.AnnAssign)) or type(node).__name__ == "TypeAlias":
                self.assign(node, cls)
            elif isinstance(node, ast.If) and is_main_guard(node.test):
                self.body(node.orelse, cls)
            elif isinstance(node, (ast.If, ast.While, ast.For, ast.AsyncFor, ast.With, ast.AsyncWith, ast.Try)) or type(node).__name__ in ("TryStar", "Match"):
                self.block(node, cls)
            elif not isinstance(node, (ast.Import, ast.ImportFrom, ast.Pass, ast.Global)) \
                    and not (isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant)):
                self.load(node, node)

    def block(self, node, cls):
        """A top-level if, try, with, loop or match: what its head calls, and the statements in it."""
        heads = [getattr(node, part, None) for part in ("test", "iter", "subject")] + [i.context_expr for i in getattr(node, "items", [])]
        for head in heads:
            if called(head):
                self.load(head, node)
        for part in ("body", "orelse", "finalbody"):
            self.body(getattr(node, part, []), cls)
        for part in (*getattr(node, "handlers", []), *getattr(node, "cases", [])):
            self.body(part.body, cls)

    def load(self, what, node):
        func = getattr(getattr(what, "value", what), "func", None)
        self.loads.append(Load(dump(what), node.lineno, dotted(func).rpartition(".")[2] if func is not None else "", route_of(getattr(what, "value", what))))

    def define(self, node, cls):
        first = min([node.lineno, *(d.lineno for d in node.decorator_list)])
        lines = (first, node.end_lineno)
        if cls:
            self.members.setdefault((cls, node.name), lines)
        else:
            self.names.setdefault(node.name, lines)
            self.routes[node.name] = next(filter(None, map(route_of, node.decorator_list)), "")
        if isinstance(node, ast.ClassDef):
            head = [*node.decorator_list, *node.bases, *(k.value for k in node.keywords)]
            self.body(node.body, node.name)
        else:
            head = [*node.decorator_list, *node.args.defaults, *(d for d in node.args.kw_defaults if d)]
        self.values[f"{cls}.{node.name}"] = (first, called(*head) | {dotted(d) for d in node.decorator_list})

    def assign(self, node, cls):
        value = getattr(node, "value", None)
        for name in py_targets(node):
            lines = (node.lineno, node.end_lineno)
            if cls:
                self.members.setdefault((cls, name), lines)
            else:
                self.names.setdefault(name, lines)
            self.values[f"{cls}.{name}"] = (node.lineno, called(value))
            if name not in ("__all__", "__slots__") and isinstance(value, (ast.Dict, ast.List, ast.Set, ast.Tuple)):
                items = value.keys if isinstance(value, ast.Dict) else value.elts
                self.entries[f"{cls}.{name}".lstrip(".")] = {self.entry(i): i.lineno for i in items if i is not None}
        if any(isinstance(t, (ast.Attribute, ast.Subscript)) for t in getattr(node, "targets", [])):
            self.load(node, node)

    def entry(self, node):
        if isinstance(node, ast.Constant):
            return str(node.value)
        return " ".join((ast.get_source_segment(self.text, node) or "?").split())

    def reaches(self, tree):
        bound, imports = py_imports(tree)
        docs = {id(n.value) for n in ast.walk(tree) if isinstance(n, ast.Expr) and isinstance(n.value, ast.Constant)}
        calls = {id(n.func): n for n in ast.walk(tree) if isinstance(n, ast.Call)}
        inner = {id(n.value) for n in ast.walk(tree) if isinstance(n, ast.Attribute)}
        used = set()
        for node in ast.walk(tree):
            if isinstance(node, (ast.Name, ast.Attribute)) and id(node) not in inner and isinstance(node.ctx, ast.Load):
                name = dotted(node)
                root, dot, rest = name.partition(".")
                full = bound[root] + dot + rest if root in bound else name if not dot and name in ("eval", "exec", "compile", "__import__") else ""
                what = next((w for w, pattern in PY_REACH if full and re.match(pattern, full)), None)
                if what and HARMLESS.search(full):
                    used.add(bound.get(root, root))
                elif what:
                    used.add(bound.get(root, root))
                    self.reach.append(Reach(dump(calls.get(id(node), node)), node.lineno, what, name))
            elif isinstance(node, ast.Constant) and isinstance(node.value, (str, bytes)) and id(node) not in docs:
                text = node.value if isinstance(node.value, str) else node.value.decode("latin-1")
                self.reach.extend(Reach(host, node.lineno, "holds the web address", host) for host in hosts(text))
        for full, line in imports:
            what = next((w for w, pattern in PY_REACH if re.match(pattern, full)), None)
            if what and not HARMLESS.search(full) and full not in used and full.partition(".")[0] not in used:
                self.reach.append(Reach(f"import {full}", line, "imports what " + what, full))


def py_uses(text, words, _path):
    """[(word, line, how)] where code reads a word: "here" by its bare name, "far" by a name the file
    imports or through a module, "member" as an attribute of anything. A string, __all__ or an import is no use."""
    tree = py_tree(text)
    bound, _ = py_imports(tree)
    stars = any(isinstance(n, ast.ImportFrom) and n.names[0].name == "*" for n in ast.walk(tree))
    for node in ast.walk(tree):
        if isinstance(node, ast.Name) and not isinstance(node.ctx, ast.Store):
            original = bound.get(node.id, "").rpartition(".")[2]
            if original in words:
                yield original, node.lineno, "far"
            if node.id in words:
                yield node.id, node.lineno, "far" if stars else "here"
        elif isinstance(node, ast.Attribute) and node.attr in words:
            yield node.attr, node.lineno, "far" if dotted(node).partition(".")[0] in bound else "member"
        elif isinstance(node, ast.keyword) and node.arg in words:
            yield node.arg, node.value.lineno, "member"


# --- Go and JavaScript: comments and strings blanked, then patterns ---------------------------------------

REGEX_BEFORE = re.compile(r"(?:[(,=:\[!&|?{;+\-*%~^]|=>|\b(?:return|typeof|case|in|of|do|else))\s*$|^\s*$")
IN_WORD = re.compile(r"(?<![\w$])(?!(?:return|case|typeof|in|of|from|import|export|as|else|do|default|void|delete|throw|yield|await|extends|new)$)[\w$]+$|[\w$]{12}$")
IN_ADDRESS = re.compile(r"\b(?:https?|wss?):$")   # in a tag's text
JS_REGEX = re.compile(r"/(?![*/])(?:\\.|\[(?:\\.|[^\]\\\n])*\]|[^/\\\n\[])+/")


def spaces(text):
    return re.sub(r"[^\n]", " ", text)


def quoted(text, pos, quote, lang):
    """From inside a string or template: where it ends, and whether that is at a ${."""
    size = len(text)
    while pos < size:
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
    if quote == "`":
        raise Unreadable("a string that does not end")
    return size, False


def blank(text, lang):
    """The text with comments and strings, and with comments alone, as spaces, each character in its
    place; code in a template's ${...} stays. A file whose brackets do not add up is not read."""
    code, plain = [], []
    nest, stack = [], []         # open templates (the bracket depth at their ${), and open brackets
    before, seen = "", 0         # the last code there, a run of blanks as one, and the pieces it holds
    i, size = 0, len(text)
    while i < size:
        for piece in code[seen:]:
            before = (before + piece.rstrip())[-24:] if piece.strip() else before.rstrip() + " "
        seen = len(code)
        c, end = text[i], i + 1
        if text.startswith("/*", i) or (text.startswith("//", i) and not (lang == "js" and IN_ADDRESS.search(text[max(0, i - 7):i]))):
            mark = "\n" if text[i + 1] == "/" else "*/"
            end = text.find(mark, i + 2)
            if end < 0 and mark == "*/":
                raise Unreadable("a comment that does not end")
            end = size if end < 0 else end + (2 if mark == "*/" else 0)
            code.append(spaces(text[i:end]))
            plain.append(spaces(text[i:end]))
        elif c == "'" and lang == "js" and IN_WORD.search(text[max(0, i - 12):i]):   # Here's, in a tag's text
            code.append(" ")
            plain.append(c)
        elif c in "\"'`" or (c == "}" and nest and nest[-1] == len(stack)):
            if c == "}":
                nest.pop()
            end, opened = quoted(text, end, "`" if c == "}" else c, lang)
            code.append((")" if c == "}" else c) + spaces(text[i + 1:end - (2 if opened else 0)]) + ("+(" if opened else ""))
            plain.append(text[i:end])
            if opened:
                nest.append(len(stack))
        else:
            regex = JS_REGEX.match(text, i) if c == "/" and lang == "js" and REGEX_BEFORE.search(before) else None
            if regex:
                end = regex.end()
                code.append('"' + spaces(text[i + 1:end]))
            else:
                brackets(c, stack)
                code.append(c)
            plain.append(text[i:end])
        i = end
    if stack or nest:
        raise Unreadable("brackets that do not close")
    return "".join(code), "".join(plain)


def brackets(c, stack):
    if c in "([{":
        stack.append(c)
    elif c in ")]}" and (not stack or "([{".index(stack.pop()) != ")]}".index(c)):
        raise Unreadable("brackets that do not match")


JOINS_AFTER = re.compile(r"(?:[=,*/%&|?:.<(\[{^~]|(?<!\+)\+|(?<!-)-|(?<![\w$)\]])!|=>|(?<![\w$.])(?:extends|implements|return|new|typeof|await|else|const|let|var|function|class|export|default|async))\s*$")
JOINS_BEFORE = re.compile(r"\s*(?:[=,+\-*/%&|?:.<>)\]{^]|(?:else|catch|finally|as|extends|implements|instanceof|in|satisfies)\b|(?:from|of)\b(?!\s*\())")


def statements(code):
    """(start, end) of each top-level statement of blanked code: split at ; and at the end of a line or
    a block, unless what stands on either side carries on."""
    depth, start = 0, 0
    for i, c in enumerate(code):
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        if depth:
            continue
        rest = code[i + 1:i + 200]
        ends = c == ";" or (c == "\n" and not JOINS_AFTER.search(code[max(start, i - 40):i]) and not JOINS_BEFORE.match(rest)) \
            or (c == "}" and re.match(r"[ \t]*[\w$(!]", rest) and not JOINS_BEFORE.match(rest))
        if ends:
            if code[start:i + 1].strip(" \t\n;"):
                yield start, i + 1
            start = i + 1
    if code[start:].strip(" \t\n;"):
        yield start, len(code)


def split_top(text, mark=","):
    """The parts of a text between its top-level commas (or another mark)."""
    depth, start = 0, 0
    for i, c in enumerate(text):
        depth += (c in "([{") - (c in ")]}")
        if c == mark and depth == 0:
            yield text[start:i]
            start = i + 1
    yield text[start:]


DECLARED = re.compile(r"\s*(?:[\w$]+\s*!?|[{\[].*[}\]])\s*(?::.*)?", re.S)


def declarations(text):
    """The parts of a const, let or var, one to a name: a comma between a type's < and > ends none."""
    parts = []
    for part in split_top(text):
        open_type = parts and "=" not in part and len(parts[-1]) < 2000 and len(re.findall(r"(?<=[\w$])<", parts[-1])) > len(re.findall(r"(?<!=)>", parts[-1]))
        if parts and (not DECLARED.fullmatch(next(split_top(part, "="))) or (open_type and re.search(r"(?<!=)>", text[len(",".join(parts)) + 1:]))):
            parts[-1] += "," + part
        else:
            parts.append(part)
    return parts


CALLS = re.compile(r"(?!(?:if|for|while|switch|catch|function|func|return|typeof|require|import)\b)(?<![\w$])[\w$]+\s*(?:\?\.\s*)?(?:<[^<>()]*>\s*)?\(|\)\s*\(|\bnew\s+[\w$]")
JS_FUNCTION = re.compile(r"\s*(?:async\s*)?(?:function\b|(?:\([^()]*(?:\([^()]*\)[^()]*)*\)|[\w$]+)\s*(?::[^=]*)?=>)")


class TextFile(Source):
    lang = ""

    def __init__(self, text):
        super().__init__()
        self.code, self.plain = blank(text, self.lang)
        self.starts = [0, *(m.end() for m in re.finditer("\n", text))]
        for start, end in statements(self.code):
            start += len(self.code[start:end]) - len(self.code[start:end].lstrip(" \t\n;"))
            self.statement(self.code[start:end].rstrip(" \t\n;"), start)
        self.reaches()
        for number, line in enumerate(self.plain.split("\n"), 1):
            self.reach.extend(Reach(host, number, "holds the web address", host) for host in hosts(line))

    def line(self, pos):
        low, high = 0, len(self.starts)
        while high - low > 1:
            middle = (low + high) // 2
            low, high = (middle, high) if self.starts[middle] <= pos else (low, middle)
        return low + 1

    def span(self, start, text):
        return self.line(start), self.line(start + len(text) - 1 if text else start)

    def load(self, start, text, called=""):
        plain = self.plain[start:start + len(text)]
        route = re.match(r"[\w$.\s]+\.\s*[\w$]+\s*\(\s*['\"`](/[^'\"`]+)", plain)
        self.loads.append(Load(" ".join(plain.split()), self.line(start), called, route.group(1) if route else ""))

    def add(self, name, start, text, value=""):
        self.names.setdefault(name, self.span(start, text))
        self.values["." + name] = (self.line(start), {" ".join(c.split()) for c in CALLS.findall(value)})

    def hits(self, pattern, what):
        """Each place the pattern matches code, with the statement's line as its key."""
        for hit in re.finditer(pattern, self.code):
            number = self.line(hit.start())
            row = self.plain[self.starts[number - 1]:].partition("\n")[0]
            self.reach.append(Reach(" ".join(row.split()), number, what, " ".join(hit.group().split()).strip(" (")))

    def statement(self, text, start):
        raise NotImplementedError

    def reaches(self):
        raise NotImplementedError


class JsFile(TextFile):
    lang = "js"
    HEAD = re.compile(r"(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:abstract\s+)?(?:async\s+)?(function\s*\*?|class|const\s+enum|interface|type|enum|namespace)\s+([\w$]+)")
    VARS = re.compile(r"(?:export\s+)?(?:declare\s+)?(?:const|let|var|using)\b\s*(?!enum\b)")
    EXPORTS = re.compile(r"(?:module\s*\.\s*)?exports\s*\.\s*([\w$]+)\s*=(?!=)|module\s*\.\s*exports\s*=(?!=)")

    def statement(self, text, start):
        text = re.sub(r"^(?:@[\w$.]+(?:\([^()]*\))?\s*)+", lambda m: spaces(m.group()), text)
        head, names, exported = self.HEAD.match(text), self.VARS.match(text), self.EXPORTS.match(text)
        if head:
            self.add(head.group(2), start, text)
            if head.group(1) == "class":
                self.class_body(head.group(2), text, start)
        elif names:
            self.variables(text, start, names.end())
        elif exported:
            if exported.group(1):
                self.add(exported.group(1), start, text)
        elif re.match(r"import\s*['\"]", text):
            self.load(start, text)
        elif re.match(r"(?:import\b(?!\s*\()|export\s*(?:type\s*)?[{*]|if\s*\(\s*(?:require\s*\.\s*main|import\s*\.\s*meta))", text):
            pass
        else:
            body = re.sub(r"^export\s+default\b", "", text)
            plain = re.sub(r"^\s*(?:async\s+)?(?:function\b|class\b)", "", body)
            if plain == body and not JS_FUNCTION.match(body) and (CALLS.search(body) or re.search(r"[\w$\])]\s*=(?![=>])|\bdelete\b|\+\+|--", body)):
                called = re.match(r"\s*(?:await\s+|void\s+)?(?:[\w$]+\s*\.\s*)*([\w$]+)\s*\(", body)
                self.load(start, text, called.group(1) if called else "")

    def variables(self, text, start, at):
        for part in declarations(text[at:]):
            left = next(split_top(part, "="))
            equals, value = part[len(left):len(left) + 1], part[len(left) + 1:]
            left = left.strip()
            names = re.findall(r"([\w$]+)\s*(?=[,}\]\[{]|$)", re.sub(r"=[^,{}\[\]]*", "", left)) if left[:1] in "{[" else re.findall(r"^[\w$]+", left)
            value = "" if not equals or JS_FUNCTION.match(value) else value
            offset = start + at + len(part) - len(part.lstrip())
            for name in names:
                self.add(name, offset, part.strip(), value)
            at += len(part) + 1

    def class_body(self, cls, text, start):
        depth = 0
        for hit in re.finditer(r"[({\[]|[)}\]]|(?<![\w$.])[\w$]+(?=\s*(?:<[^<>]{0,200}>\s*)?\([^;]{0,300}?\)[^;{}()]{0,200}\{)", text):
            if len(hit.group()) == 1 and hit.group() in "([{)]}":
                depth += 1 if hit.group() in "([{" else -1
            elif depth == 1 and hit.group() not in ("constructor", "if", "for", "while", "switch", "catch"):
                self.members.setdefault((cls, hit.group()), (self.line(start + hit.start()),) * 2)

    def reaches(self):
        for what, pattern in JS_REACH:
            self.hits(pattern, what)
        module = r"""['"](?:node:)?(%s)(?:/[\w/.-]*)?['"]""" % "|".join(JS_MODULES)
        for hit in re.finditer(r"(?:\bfrom\s*|\brequire\s*\(\s*|\bimport\s*\(?\s*)" + module, self.plain):
            number = self.line(hit.start(1))
            self.reach.append(Reach(f"import {hit.group(1)}", number, "imports what " + JS_MODULES[hit.group(1)], hit.group(1)))
            row = re.search(r"\b(?:import|const|let|var)\b([\w$\s{},:*]*=?\s*(?:await\s*)?)$", self.plain[max(0, hit.start() - 2000):hit.start()])
            for name in re.findall(r"[\w$]+", re.sub(r"[\w$]+\s*(?:\bas\b|:)\s*|\btype\b", " ", row.group(1))) if row else []:
                if name not in ("from", "as", "await", "require"):
                    self.hits(rf"(?<![\w$.]){re.escape(name)}\s*(?:\.\s*[\w$]+\s*)*\(", JS_MODULES[hit.group(1)])


class GoFile(TextFile):
    lang = "go"

    def statement(self, text, start):
        func = re.match(r"func\s+([\w]+)\s*[(\[]", text)
        method = re.match(r"func\s*\(\s*(?:\w+\s+)?\*?\s*(\w+)[^)]*\)\s*(\w+)", text)
        group = re.match(r"(var|const|type)\b\s*(\(?)", text)
        if func and func.group(1) == "init":
            self.load(start, text)
        elif func and func.group(1) != "main":
            self.add(func.group(1), start, text)
        elif method:
            self.members.setdefault((method.group(1), method.group(2)), self.span(start, text))
        elif group and group.group(2):
            inside = text[group.end():text.rfind(")")]
            for a, b in statements(inside):
                a += len(inside[a:b]) - len(inside[a:b].lstrip(" \t\n;"))
                self.declare(inside[a:b].rstrip(" \t\n;"), start + group.end() + a, group.group(1))
        elif group:
            self.declare(text[group.end():], start + group.end(), group.group(1))

    def declare(self, text, start, word):
        hit = re.match(r"\w+(?:\s*,\s*\w+)*", text)
        if not hit:
            return
        value = text.partition("=")[2] if word == "var" else ""
        if re.match(r"\s*func\b", value) and value.rstrip().endswith("}"):   # a function, not a call of one
            value = ""
        value = re.sub(r"\(\s*\*[\w.]+\s*\)\s*\(\s*nil\s*\)", "", value)
        names = set(re.findall(r"\w+", hit.group())) - {"_"}
        for name in names:
            self.add(name, start, text, value)
        if not names and CALLS.search(value):
            self.load(start, text)

    def imports(self):
        """[(name in the file, path, line)]."""
        for block in re.finditer(r"^import\s*(?:\(([^)]*)\)|([^\n]*))", self.plain, re.M):
            part = 1 if block.group(1) is not None else 2
            for hit in re.finditer(r"([\w.]+)?\s*[\"`]([^\"`\n]+)[\"`]", block.group(part)):
                path = hit.group(2)
                last = re.sub(r"^go-|\.go$", "", re.sub(r"/v\d+$", "", path).rpartition("/")[2])
                yield hit.group(1) or last, path, self.line(block.start(part) + hit.start(2))

    def reaches(self):
        for name, path, line in self.imports():
            if name == "_":
                self.loads.append(Load(f"import {path}", line, ""))
            elif path in GO_REACH:
                what, names = GO_REACH[path]
                before = len(self.reach)
                self.hits(rf"(?<![\w.])(?:{names})\s*\(" if name == "." else rf"(?<![\w.]){re.escape(name)}\s*\.\s*(?:{names})\b", what)
                if len(self.reach) == before and names == r"\w+":
                    self.reach.append(Reach(f"import {path}", line, "imports what " + what, path))


JS_NOT_USE = re.compile(r"\bexport\s*(?:type\s*)?\{[^}]*\}|\bexport\s+default\s+[\w$]+\s*(?=[;\n]|$)|\bmodule\s*\.\s*exports\s*=\s*(?:\{[\w\s,$:]*\}|[\w$]+\s*(?=[;\n]|$))"
                        r"|\bimport\b[^;(]*?\bfrom\b|(?:module\s*\.\s*)?exports\s*\.\s*[\w$]+\s*=")
JS_IMPORT = re.compile(r"\bimport\b([^;(]*?)\bfrom\b|\b(?:const|let|var)\s*([^=;]*?)=\s*(?:await\s+)?(?:require|import)\s*\(")


def js_uses(text, words, _path):
    code, _ = blank(text, "js")
    bound, whole = {}, set()       # what the file imports: {name here: its own name}, and whole modules
    for hit in JS_IMPORT.finditer(code):
        names = hit.group(1) or hit.group(2) or ""
        for own, here in re.findall(r"([\w$]+)(?:\s*(?:\bas\b|:)\s*([\w$]+))?", "".join(re.findall(r"\{([^}]*)\}", names))):
            bound[here or own] = own
        whole.update(re.findall(r"[\w$]+", re.sub(r"\{[^}]*\}|\bas\b|\btype\b", " ", names)))
    code = JS_NOT_USE.sub(lambda m: spaces(m.group()), code)
    for number, line in enumerate(code.split("\n"), 1):
        for hit in re.finditer(r"(?:([\w$]+)\s*(?:\?\.|\.)\s*|(\.)\s*)?(?<![\w$])([\w$]+)", line):
            for name, root in ((hit.group(1), None), (hit.group(3), hit.group(1) or hit.group(2))):
                if not name:
                    continue
                if root:
                    if name in words:
                        yield name, number, "far" if root in whole else "member"
                elif bound.get(name) in words:
                    yield bound[name], number, "far"
                elif name in words and not (name == hit.group(3) and re.match(r"\s*:", line[hit.end():]) and re.search(r"(?:^|[{,])\s*$", line[max(0, hit.start() - 40):hit.start()])):
                    yield name, number, "far" if name in whole else "here"


def go_uses(text, words, _path):
    source = GoFile(text)
    names = {name for name, _, _ in source.imports()}
    here = "far" if "." in names else "here"
    code = re.sub(r"^func\s*\([^)]*\)\s*\w+", lambda m: spaces(m.group()), source.code, flags=re.M)   # a method's own name
    for number, line in enumerate(code.split("\n"), 1):
        for hit in re.finditer(r"(?:(\w+)\s*\.\s*|(\.)\s*)?(?<!\w)(\w+)", line):
            root = hit.group(1) or hit.group(2)
            if hit.group(1) in words:
                yield hit.group(1), number, here
            if hit.group(3) in words:
                yield hit.group(3), number, ("far" if root in names else "member") if root else here


READERS = {"py": PyFile, "go": GoFile, "js": JsFile}
USES = {"py": py_uses, "go": go_uses, "js": js_uses}


# --- the check -------------------------------------------------------------------------------------------

class Check:
    def __init__(self, repo, base, tree, ticket):
        self.repo, self.base, self.tree, self.ticket = repo, base, tree, ticket
        self.words = set(re.findall(r"\w+", ticket)) | set(re.findall(r"[\w$]+", ticket))
        self.read, self.unread, self.others, self.tests = {}, [], [], 0
        self.reach, self.names, self.loads = [], [], []
        self.unsearched = collections.Counter()
        # What the changed files held in the base, by language: code moved from one is not new.
        self.old_names, self.old_loads, self.old_reach = {}, {}, {}

    def run(self):
        todo, gone = [], {}
        for status, path in changes(self.repo, self.base, self.tree):
            lang = lang_of(path)
            if TESTS.search(path):
                self.tests += status != "D"
            elif not lang:
                self.others += [path] if status != "D" else []
            else:
                was = self.remember(path, lang) if status != "A" else None
                if status != "D":
                    todo.append((path, lang, was))
                elif was:
                    gone.setdefault(lang, []).append(was)
        for path, lang, was in todo:
            try:
                now = READERS[lang](text_at(self.repo, self.tree, path))
            except Unreadable:
                self.unread.append(path)
                continue
            self.read[lang] = self.read.get(lang, 0) + 1
            self.file(path, lang, was or self.renamed(now, gone.get(lang, [])), now)
        self.drop_used()

    @staticmethod
    def renamed(now, gone):
        """The deleted file that a new one was before: the one it shares most names with, half of them at least."""
        same = max(gone, key=lambda old: len(old.names.keys() & now.names.keys()), default=None)
        return same if same and len(same.names.keys() & now.names.keys()) * 2 >= max(1, len(same.names)) else None

    def remember(self, path, lang):
        try:
            was = READERS[lang](text_at(self.repo, self.base, path))
        except (Unreadable, RuntimeError):
            return None
        self.old_names.setdefault(lang, set()).update(was.names)
        self.old_loads.setdefault(lang, collections.Counter()).update(x.key for x in was.loads)
        self.old_reach.setdefault(lang, collections.Counter()).update((x.key, x.what) for x in was.reach)
        return was

    def asked(self, name):
        return name in self.words

    def holds(self, text, edge=r"\w"):
        """Whether the ticket holds a text by itself, not as a part of a longer word or number."""
        start, end = rf"(?<!{edge})" if re.match(r"\w", text) else "", rf"(?!{edge})" if re.search(r"\w$", text) else ""
        return not text or bool(re.search(r"\w", text) and re.search(start + re.escape(text) + end, self.ticket, re.I))

    def has(self, route):
        """Whether the ticket holds a web path, or the part of it before a parameter."""
        fixed = re.split(r"[<{:*$]", route or "")[0].rstrip("/")
        return bool(fixed) and fixed in self.ticket

    def file(self, path, lang, was, now):
        for name, lines in now.names.items():
            called = FRAMEWORK[lang].match(name) or (lang == "js" and JS_ROUTES.search(path) and JS_ROUTE_NAME.match(name)) \
                or (lang == "py" and PY_MIGRATIONS.search(path) and PY_MIGRATION_NAME.match(name)) or self.has(now.routes.get(name))
            if name not in self.old_names.get(lang, ()) and not self.asked(name) and not called:
                self.names.append(Name(path, name, lines))
        fresh = [x.line for x in now.loads if not self.take(self.old_loads, lang, x.key) and not self.asked(x.called) and not self.has(x.route)]
        if was:
            fresh += self.within(path, was, now)
        if fresh:
            self.loads.append((path, sorted(set(fresh))))
        for x in now.reach:
            if not self.take(self.old_reach, lang, (x.key, x.what)) and not (x.what.startswith("holds") and self.holds(x.hit, r"[\w-]|(?<=\w)\.(?=\w)")):
                self.reach.append((path, x.line, x.what, x.hit))

    @staticmethod
    def take(old, lang, key):
        """Whether the base held this too: each of its copies stands for one here."""
        left = old.get(lang, {})
        if left.get(key, 0) > 0:
            left[key] -= 1
            return True
        return False

    def within(self, path, was, now):
        """New members, entries and calls in what the file had before; returns the lines of the calls."""
        for (cls, name), lines in now.members.items():
            if (cls in was.names or any(c == cls for c, _ in was.members)) and (cls, name) not in was.members \
                    and not self.asked(name) and not FRAMEWORK[lang_of(path)].match(name):
                self.names.append(Name(path, name, lines, "member", f"{cls}.{name}"))
        for name, found in now.entries.items():
            for entry, line in found.items():
                if name in was.entries and entry not in was.entries[name] and not self.holds(entry):
                    self.names.append(Name(path, entry, (line, line), "entry", name))
        return [line for name, (line, calls) in now.values.items()
                if name in was.values and any(not self.asked(re.sub(r"\W+", " ", c).split()[-1] if c.strip(" (") else "") for c in calls - was.values[name][1])]

    def drop_used(self):
        """Drop each new name that code uses, unless only other new and unused code uses it."""
        where = {}
        for lang, _, _ in LANGS:
            mine = {n.name for n in self.names if n.kind != "entry" and lang_of(n.path) == lang and len(n.name) <= MAX_NAME}
            if mine:
                self.search(lang, mine, where)
        left = {n for n in self.names if n.kind != "entry"}
        inside = {}         # (path, line): the listed names whose code that line is
        for n in left:
            for line in range(n.first, n.last + 1):
                inside.setdefault((n.path, line), []).append(n)
        uses, holds = {}, {}   # each name's uses, and the names whose uses stand in a name's own code
        for n in left:
            uses[n] = [(p, line) for p, line, how in where.get((lang_of(n.path), n.name), []) if self.reads(n, p, how)]
            for place in uses[n]:
                for m in inside.get(place, []):
                    holds.setdefault(m, set()).add(n)
        todo = list(left)
        while todo:
            n = todo.pop()
            if n not in left:
                continue
            free = [p for p, line in uses[n] if not any(m in left for m in inside.get((p, line), []))]
            n.used_by = "tests" if free else "list" if any(m is not n for place in uses[n] for m in inside.get(place, []) if m in left) else ""
            if any(not TESTS.search(p) for p in free):
                left.discard(n)
                todo.extend(holds.get(n, ()))
        self.names = [n for n in self.names if n.kind == "entry" or n in left]

    @staticmethod
    def reads(n, path, how):
        """Whether a use found in path can be of this name, not of another that is spelled the same."""
        if n.kind == "member":
            return how in ("member", "far") or path == n.path
        near = path.rpartition("/")[0] == n.path.rpartition("/")[0] if lang_of(path) == "go" else path == n.path
        return how == "far" or (how == "here" and near)

    def search(self, lang, words, where):
        """Where the tree's code reads the words: the files that hold one, as many as MAX_SEARCH."""
        args = [a for w in sorted(words) for a in ("-e", w)]
        out = git(self.repo, "grep", "-l", "-z", "-F", "-w", "-I", "--no-textconv", "--no-color", *args, self.tree, "--", *GLOBS[lang], ok=(0, 1))
        files = [f.split(":", 1)[1] for f in out.decode("utf-8", "surrogateescape").split("\0") if f]
        changed = {n.path for n in self.names}
        files.sort(key=lambda f: (f not in changed, f))
        self.unsearched[lang] += len(files[MAX_SEARCH:])
        for path in files[:MAX_SEARCH]:
            try:
                found = list(USES[lang](text_at(self.repo, self.tree, path), words, path))
            except Unreadable:
                self.unsearched[lang] += 1
                continue
            for word, line, how in found:
                where.setdefault((lang, word), []).append((path, line, how))

    # --- what the PR says ---

    def lines(self):
        rows = {}
        for path, number, what, hit in dict.fromkeys(self.reach):
            rows.setdefault((path, what, hit), []).append(number)
        out = [f"{span(path)} line {at(numbers)} {what}: {span(hit)}" for (path, what, hit), numbers in rows.items()]
        for n in self.names:
            if n.kind == "entry":
                out.append(f"{span(n.path)} line {n.first} adds {span(n.name)} to {span(n.shown)}")
                continue
            missed = self.unsearched[lang_of(n.path)]
            who = {"tests": "which only tests use", "list": "which only other code listed here uses"}.get(n.used_by, "which no other code uses by name")
            out.append(f"{span(n.path)} line {n.first} adds {span(n.shown)}, {who}" + (f" ({missed} file(s) with such a name not searched)" if missed else ""))
        for path, numbers in self.loads:
            out.append(f"{span(path)} line {at(numbers)}: runs when the file is loaded")
        return out

    def missed(self):
        """The code files it should have read and could not, by name."""
        names = ", ".join(map(span, self.unread[:MAX_NAMED])) + (f" and {len(self.unread) - MAX_NAMED} more" if len(self.unread) > MAX_NAMED else "")
        return f"{len(self.unread)} code file(s) could not be read, so read them yourself: {names}" if self.unread else ""

    def scope(self):
        read = [f"{self.read[key]} {label}" for key, label, _ in LANGS if key in self.read]
        text = "Read: " + (", ".join(read) + " file(s)" if read else "no file")
        skipped = self.others
        if skipped:
            ends = sorted({ending(p) for p in skipped})
            text += f"; not read: {len(skipped)} other file(s) ({', '.join(ends[:6])}{', ...' if len(ends) > 6 else ''})"
        if self.tests:
            text += f"{' and' if skipped else '; not read:'} {self.tests} test file(s)"
        return text + ". It goes by names, so extra code inside the ticket's own functions, or made to hide, gets past it."


def at(numbers):
    return f"{numbers[0]} and {len(numbers) - 1} more" if len(numbers) > 1 else f"{numbers[0]}"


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
    lines, missed = check.lines(), check.missed()
    if not lines and missed:
        return [f"**Not in the ticket?** {missed}. In the rest nothing stood out to a check by name (no proof). " + check.scope()]
    if not lines:
        return ["**Not in the ticket?** Nothing stood out to a check by name (no proof). " + check.scope()]
    shown = lines[:MAX_SHOWN]
    out = [f"**Not in the ticket?** {len(lines)} thing(s) to look at. A check by name, not an AI: often fine, no verdict."]
    out += [f"- {line}" for line in [*([missed] if missed else []), *shown]]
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
