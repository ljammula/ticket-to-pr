#!/usr/bin/env python3
"""The failing tests that `ticket-to-pr --gate-only --prove` plants, one per language.

prove.py <repo> <tree> <out>: for each language of <tree> with tests, one line on stdout:

    <language> TAB <path> TAB <other folders with tests, not tried>    the new file is <out>/<language>
    <language> TAB - TAB <why nothing was planted>

Each file sits beside an existing test and is written for that test's runner. Its failure message is put
together when the test runs, so the message (PROVE_MARK in prove.sh) is in a log only if the test ran: a linter or a compiler
that prints the file's lines never prints it. Reads git's objects only; runs nothing of the repo.
"""
import collections
import json
import posixpath
import re
import subprocess
import sys
SKIP = re.compile(r"(^|/)(node_modules|vendor|testdata|third_party|\.venv|venv|dist|build)/")
# Suites a gate often leaves out on purpose: planted there only when the repo has no other test.
SLOW = re.compile(r"(^|[/_.-])(e2e|integration|playwright|cypress|acceptance|live|bench|benchmarks?)([/_.-]|$)", re.I)
TESTS = {
    "Go": re.compile(r"[^/]_test\.go$"),
    "Python": re.compile(r"(^|/)(test_[^/]*|[^/]+_test)\.py$"),
    "JavaScript": re.compile(r"[^/]\.(test|spec)\.[cm]?[jt]sx?$"),
}
CODE = {"Go": re.compile(r"\.go$"), "Python": re.compile(r"\.py$"), "JavaScript": re.compile(r"\.[cm]?[jt]sx?$")}


def git(repo, *args):
    done = subprocess.run(["git", "-C", repo, *args], capture_output=True, check=True)
    return done.stdout.decode("utf-8", "replace")


class Tree:
    def __init__(self, repo, tree):
        self.repo, self.tree = repo, tree
        names = git(repo, "ls-tree", "-r", "-z", "--name-only", tree).split("\0")
        # a name with a tab or a newline would break the lines this prints
        self.files = {n for n in names if n and n.isprintable() and not SKIP.search(n)}

    def text(self, path):
        return git(self.repo, "cat-file", "blob", "%s:%s" % (self.tree, path))


def neighbour(tests):
    """A test in the folder that holds the most of them, and the other folders."""
    main = [t for t in tests if not SLOW.search(t)] or tests
    folders = collections.Counter(posixpath.dirname(t) for t in main)
    best = min(folders, key=lambda d: (-folders[d], d))
    others = sorted({posixpath.dirname(t) for t in tests} - {best})
    return min(t for t in main if posixpath.dirname(t) == best), others


def go_test(tree, beside):
    text = tree.text(beside)
    package = re.search(r"^package[ \t]+(\w+)", text, re.M)
    if not package:
        return None, "no package line in " + beside
    if re.search(r"^//go:build ", text, re.M):
        return None, "%s has a build tag" % beside
    body = (
        'package %s\n\nimport (\n\t"strings"\n\t"testing"\n)\n\n'
        "// TestTicketToPrPlanted is planted by ticket-to-pr --prove: it must fail.\n"
        'func TestTicketToPrPlanted(t *testing.T) {\n\tt.Fatal(strings.Join([]string{"ticket-to-pr", "planted"}, "-"))\n}\n'
    ) % package.group(1)
    return "zz_ticket_to_pr_test.go", body


def python_test(_tree, beside):
    # unittest's own class: pytest and `python -m unittest` both run it, whatever python_classes says.
    name = "ticket_to_pr_test.py" if beside.endswith("_test.py") else "test_ticket_to_pr.py"
    return name, (
        '"""Planted by ticket-to-pr --prove: it must fail."""\n\nimport unittest\n\n\n'
        "class TicketToPrTest(unittest.TestCase):\n"
        '    """One test, and it fails."""\n\n'
        "    def test_planted(self) -> None:\n"
        '        """Fail with a message that is put together here."""\n'
        '        self.fail("-".join(["ticket-to-pr", "planted"]))\n'
    )


def js_runner(tree, beside):
    """vitest, jest or node: from the test's own import, else the nearest package.json that names one."""
    text = tree.text(beside)
    for runner, pattern in (("vitest", r"['\"]vitest['\"]"), ("jest", r"['\"]@jest/globals['\"]"), ("node", r"['\"]node:test['\"]")):
        if re.search(r"(from|require\()\s*" + pattern, text):
            return runner
    folder = posixpath.dirname(beside)
    while True:
        path = posixpath.join(folder, "package.json")
        if path in tree.files:
            try:
                package = json.loads(tree.text(path))
                script = str((package.get("scripts") or {}).get("test", ""))
                named = {**(package.get("dependencies") or {}), **(package.get("devDependencies") or {})}
            except (ValueError, AttributeError, TypeError):
                script, named = "", {}
            for runner, in_script in (("vitest", r"\bvitest\b"), ("jest", r"\bjest\b"), ("node", r"\bnode\b.*--test\b")):
                if re.search(in_script, script):
                    return runner
            for runner in ("vitest", "jest"):
                if runner in named:
                    return runner
        if not folder:
            return None
        folder = posixpath.dirname(folder)


def js_test(tree, beside):
    runner = js_runner(tree, beside)
    if not runner:
        return None, "the runner of %s is not Jest, Vitest or node --test" % beside
    text = tree.text(beside)
    quote = "'" if text.count("'") > text.count('"') else '"'
    end = ";" if re.search(r";[ \t]*$", text, re.M) else ""
    module = {"vitest": "vitest", "node": "node:test", "jest": "@jest/globals"}[runner]
    head = ""
    if runner != "jest" or "@jest/globals" in text:
        if runner != "vitest" and re.search(r"\brequire\(", text) and not re.search(r"^import\b", text, re.M):
            head = "const { it } = require(Q%sQ)E\n\n" % module
        else:
            head = "import { it } from Q%sQE\n\n" % module
    body = head + "it(Qticket-to-pr: planted, it must failQ, () => {\n  throw new Error([Qticket-to-prQ, QplantedQ].join(Q-Q))E\n})E\n"
    suffix = TESTS["JavaScript"].search(beside).group(0)[1:]
    return "ticket-to-pr" + suffix, body.replace("Q", quote).replace("E\n", end + "\n")


WRITE = {"Go": go_test, "Python": python_test, "JavaScript": js_test}


def plan(tree):
    """(language, path or None, other folders or the reason, body) for each language the tree has."""
    for language, pattern in TESTS.items():
        tests = [f for f in tree.files if pattern.search(f)]
        if not tests:
            # a lone config file (eslint.config.js) makes no JavaScript repo
            code = any(CODE[language].search(f) for f in tree.files)
            if code and (language != "JavaScript" or "package.json" in tree.files):
                yield language, None, "no test file found to plant one beside", None
            continue
        beside, others = neighbour(tests)
        name, body = WRITE[language](tree, beside)
        path = posixpath.join(posixpath.dirname(beside), name) if name else None
        if path in tree.files:
            path, body = None, "%s is there already" % path
        if path is None:
            yield language, None, body, None
            continue
        shown = [o or "." for o in others[:5]] + (["%d more" % (len(others) - 5)] if len(others) > 5 else [])
        yield language, path, ", ".join(shown), body


def main():
    repo, tree, out = sys.argv[1:]
    for language, path, note, body in plan(Tree(repo, tree)):
        if path:
            with open(posixpath.join(out, language), "w", encoding="utf-8", newline="\n") as f:
                f.write(body)
        print("%s\t%s\t%s" % (language, path or "-", note))


if __name__ == "__main__":
    main()
