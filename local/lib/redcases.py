#!/usr/bin/env python3
"""The same named test, before and after a change (local/lib/redbase.sh, red_confirm).

    redcases.py <word> <groups> <base prefix> <base status> <change prefix> <change status>

Reads what the changed tests' two runs left: <prefix>.log, <prefix>-junit.xml (pytest) and
<prefix>-js-*.json (jest, vitest). <word> is red on base's: "red" needs a test that fails on the base
and passes with the change; "red (new API)" a test that passes with the change and could not on the base.
<groups> says whose results to read, comma-separated: go, py, js, custom (a repo's own test-cmd: any).

Prints "proven" and the tests' names, one a line; or "not proven" and why. A box wrote all of it: each
file is read as data, up to a size, and what cannot be read counts as no result. A name that turns up
twice in a run says nothing: it cannot be matched.
"""
import glob
import json
import re
import sys
import xml.etree.ElementTree as ET

MAX = 64 << 20
PASS, FAIL, SKIP, ERROR, TWICE = "pass", "fail", "skip", "error", "twice"
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
TAP = re.compile(r"^(\s*)(ok|not ok) \d+ (?:- )?(\S.*)$")
SUBTEST = re.compile(r"^(\s*)# Subtest: (.*)$")
SPEC = re.compile(r"^(\s*)([✔✖▶﹣]) (.*?)(?: \([\d.]+m?s\))?( # .*)?$")
GO_TEXT = re.compile(r"^\s*--- (PASS|FAIL|SKIP): (\S+)")
SHELL = re.compile(r"^(ok|FAIL|skip) +(\S.*)$")
DIRECTIVE = re.compile(r"\s# (skip|todo)\b.*$", re.I)
JS_FILE = re.compile(r"\.[cm]?[jt]sx?$")
JS_STATUS = {"passed": PASS, "failed": FAIL}


def read(path):
    try:
        with open(path, "rb") as f:
            data = f.read(MAX + 1)
    except OSError:
        return b""
    return data if len(data) <= MAX else b""


class Nest:
    """The titles above a line, by indentation: a nested test's name is theirs and its own."""

    def __init__(self):
        self.stack = []

    def name(self, indent, title):
        self.stack = [s for s in self.stack if s[0] < indent]
        return " > ".join([s[1] for s in self.stack] + [title])

    def open(self, indent, title):
        self.name(indent, title)
        self.stack.append((indent, title))


def go_json(lines):
    for line in lines:
        if not line.startswith("{"):
            continue
        try:
            e = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if isinstance(e, dict) and e.get("Test") and e.get("Action") in (PASS, FAIL, SKIP):
            yield f"{e.get('Package', '')} {e['Test']}", e["Action"]


def junit(path):
    data = read(path)
    if not data or b"<!DOCTYPE" in data or b"<!ENTITY" in data:
        return
    try:
        root = ET.fromstring(data)
    except (ET.ParseError, ValueError, LookupError):
        return
    for case in root.iter("testcase"):
        kinds = {child.tag for child in case}
        out = ERROR if "error" in kinds else FAIL if "failure" in kinds else SKIP if "skipped" in kinds else PASS
        yield f"{case.get('classname', '')}::{case.get('name', '')}", out


def js_json(path):
    try:
        for suite in json.loads(read(path) or b"{}").get("testResults", []):
            for t in suite.get("assertionResults", []):
                title = t.get("fullName") or t.get("title") or ""
                yield f"{suite.get('name', '')} {title}", JS_STATUS.get(t.get("status"), SKIP)
    except (ValueError, RecursionError, AttributeError, TypeError):
        return


def tap_and_spec(lines):
    """node:test's two reports, and TAP (mocha's and ava's, asked for by js_report). A file's own line is no test."""
    nest = Nest()
    for line in lines:
        if line.startswith("✖ failing tests:"):   # node's spec report lists its failures again
            return
        m = SUBTEST.match(line)
        if m:
            nest.open(len(m[1]), m[2])
            continue
        m = TAP.match(line)
        if m:
            name = DIRECTIVE.sub("", m[3])
            out = SKIP if name != m[3] else PASS if m[2] == "ok" else FAIL
        else:
            m = SPEC.match(line)
            if not m:
                continue
            name, out = m[3], {"✔": PASS, "✖": FAIL}.get(m[2], SKIP)
            if m[2] == "▶":
                nest.open(len(m[1]), name)
                continue
        if not JS_FILE.search(name):
            yield nest.name(len(m[1]), name), out


def shell(lines):
    """A shell suite's "ok   name" and "FAIL name" lines, and go test -v's."""
    for line in lines:
        m = GO_TEXT.match(line)
        if m:
            yield m[2], m[1].lower()
            continue
        m = SHELL.match(line)
        if m and not TAP.match(line):
            yield m[2].rstrip(), {"ok": PASS, "FAIL": FAIL}.get(m[1], SKIP)


def segment(lines, group):
    """A group's part of the log (red_cmd's "::tp-red:: group" lines), or all of it when it has no such line."""
    marks = [i for i, line in enumerate(lines) if line.startswith("::tp-red:: group ")]
    if not marks:
        return lines
    out = []
    for i, end in zip(marks, marks[1:] + [len(lines)]):
        if lines[i] == f"::tp-red:: group {group}":
            out += lines[i + 1:end]
    return out


def results(prefix, groups):
    """name -> outcome (TWICE for a name that is not unique), and the names read from plain text, which only the exit status backs."""
    text = ANSI.sub("", read(prefix + ".log").decode("utf-8", "replace"))
    lines = [line.rstrip("\r") for line in text.split("\n")]
    found, plain = [], []
    for g in groups:
        mine = lines if g == "custom" else segment(lines, g)
        if g in ("go", "custom"):
            found += go_json(mine)
        if g in ("py", "custom"):
            found += junit(prefix + "-junit.xml")
        if g == "js":
            for path in sorted(glob.glob(glob.escape(prefix) + "-js-*.json")):
                found += js_json(path)
        if g in ("js", "custom"):
            plain += tap_and_spec(mine)
        if g == "custom":
            plain += shell(mine)
    seen = {}
    for name, out in found + plain:
        seen.setdefault(name, []).append(out)
    return {n: o[0] if len(o) == 1 else TWICE for n, o in seen.items()}, {n for n, _ in plain}


def leaves(names):
    """Without the tests that only hold another one listed (Go's TestX of TestX/case, a describe of its tests)."""
    return [n for n in names if not any(o.startswith((n + "/", n + " > ")) for o in names)]


def judge(word, base, base_status, change, change_status, plain):
    """(names, "") or ([], why not)."""
    if base_status in (124, 137) or change_status in (124, 137):
        return [], "the changed tests ran out of time"
    if not base and not change:
        return [], "the test runner does not name its tests, so none could be matched"
    passed = [n for n, o in change.items() if o == PASS]
    if word.startswith("red (new API"):
        names, why = [n for n in passed if base.get(n) != PASS], "no named test passes with the change"
    else:
        names, why = [n for n in passed if base.get(n) == FAIL], "no named test fails on the base and passes with the change"
    if change_status != 0:
        backed = [n for n in names if n not in plain]
        if names and not backed:
            return [], "the changed tests' command fails with the change"
        names = backed
    return leaves(names), "" if names else why


def shown(name):
    """A name as one short printable line: a box wrote it."""
    name = " ".join("".join(c if c.isprintable() else " " for c in name).split())
    name = name.replace("/work/", "")
    return name if len(name) <= 120 else name[:117] + "..."


def main(argv):
    word, groups, base_prefix, base_status, change_prefix, change_status = argv
    groups = groups.split(",")
    base, _ = results(base_prefix, groups)
    change, plain = results(change_prefix, groups)
    names, why = judge(word, base, int(base_status), change, int(change_status), plain)
    print("\n".join(["proven"] + [shown(n) for n in names]) if names else f"not proven\n{why}")


if __name__ == "__main__":
    main(sys.argv[1:])
