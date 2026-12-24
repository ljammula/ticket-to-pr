#!/usr/bin/env python3
"""Mine candidate eval tasks from a repo's history: one JSON line per commit that changes code and
its tests together, small enough for one ticket.

  eval/mine.py <repo-clone> [--max N] [--since 2y] [--hard] [--cutoff DAY] [--exclude SHA]...

A candidate is a non-merge commit that touches 2-8 files and at most 300 changed lines, with at
least one test file (the kit's own TEST_FILE rule, local/lib/guard.sh) and at least one non-test
source file, and is not docs- or CI-only, nor a dependency bump. Newest first. Each line holds
repo, clone (this clone's path, for prepare.sh), commit, base (first parent), subject, files,
test_files, lines.

--hard: the selection rule for a harder set: 3-20 files, 60-800 changed lines, non-test source in
at least 2 directories or at least 3 non-test source files; each line also gets "source_dirs" and
"cross" (yes when a test file the commit does not change refers to a changed source module, so a
naive change can break tests the ticket never names: judged from the diff and the base's test
layout only). With --hard the lines come cross=yes first, then cross=no, each newest first.
--cutoff YYYY-MM-DD: only commits whose work started on or after that day (UTC), for tasks no model
saw in training: the author date, the committer date and, for a subject that names its pull request
"(#123)", the earliest author date of the pull request's own commits (fetched from origin; one that
cannot be read is left out). Each line also gets "started", the earliest of them.
--exclude SHA (repeatable, a prefix): leave that commit out.
"""
import argparse
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def test_file_regex():
    # The same rule the guard and red-on-base use, read from guard.sh so the two cannot drift.
    guard = open(os.path.join(HERE, "..", "local", "lib", "guard.sh")).read()
    m = re.search(r"^TEST_FILE='([^']*)'", guard, re.M)
    return re.compile(m.group(1))


SOURCE_EXT = (".go", ".py", ".js", ".ts", ".jsx", ".tsx", ".mjs", ".cjs", ".dart")
# Not source: docs, CI, examples, benchmarks, generated stubs, packaging.
NOT_SOURCE = re.compile(r"(^|/)(docs?|\.github|examples?|benchmarks?|testdata|vendor)/|\.pyi$")
DEP_FILES = re.compile(r"(^|/)(go\.(mod|sum)|requirements[^/]*\.txt|uv\.lock|poetry\.lock|package(-lock)?\.json|pnpm-lock\.yaml|yarn\.lock)$")
BUMP_SUBJECT = re.compile(r"\b(bump|deps?|dependabot|renovate|upgrade .* to)\b", re.I)


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True).stdout


def numstat(repo, sha):
    files, lines = [], 0
    for row in git(repo, "show", "--numstat", "--format=", "--no-renames", sha).splitlines():
        add, dele, path = row.split("\t", 2)
        files.append(path)
        lines += (int(add) if add != "-" else 0) + (int(dele) if dele != "-" else 0)
    return files, lines


def started(repo, sha, subject):
    """The day the commit's work began (YYYY-MM-DD, UTC): the earliest of its author and committer dates
    and, when the subject ends with its pull request "(#123)", of the author dates of that request's own
    commits; "" when the request cannot be read. A squash merge is dated by its merge, not its work."""
    def days(*args):
        out = subprocess.run(["git", "-C", repo, "log", "--date=format-local:%Y-%m-%d", *args], check=True,
                             capture_output=True, text=True, env={**os.environ, "TZ": "UTC"}).stdout
        return [d for d in out.split() if d]
    dates = days("-1", "--format=%ad %cd", sha)
    pr = re.search(r"\(#(\d+)\)\s*$", subject)
    if pr:
        try:
            git(repo, "fetch", "-q", "--no-tags", "origin", f"refs/pull/{pr.group(1)}/head")
            dates += days("--no-merges", "--format=%ad", "FETCH_HEAD", "--not", f"{sha}^")
        except subprocess.CalledProcessError:
            return ""
    return min(dates)


def module_refs(repo, base, path):
    """The strings a test refers to a source file by: Go: its package's import path (and the dir
    itself, for tests in the same package); Python: its dotted module name (and the package's);
    JS/TS: its relative path stem."""
    stem, ext = os.path.splitext(path)
    d = os.path.dirname(path)
    if ext == ".go":
        try:
            mod = re.search(r"^module\s+(\S+)", git(repo, "show", f"{base}:go.mod"), re.M).group(1)
        except Exception:
            mod = ""
        return {"go_dir": d, "import": (mod + "/" + d).rstrip("/") if mod else d}
    if ext == ".py":
        parts = stem.split("/")
        if parts[0] in ("src", "lib"):
            parts = parts[1:]
        if parts and parts[-1] == "__init__":
            parts = parts[:-1]
        return {"py": ".".join(parts)}
    return {"js": os.path.basename(stem)}


def cross_ref(repo, base, sources, changed, test_re):
    """yes when an unchanged test file at base refers to one of the changed source modules."""
    tests = [t for t in git(repo, "ls-tree", "-r", "--name-only", base).splitlines()
             if test_re.search(t) and t not in changed]
    cache = {}

    def body(t):
        if t not in cache:
            try:
                cache[t] = git(repo, "show", f"{base}:{t}")
            except subprocess.CalledProcessError:
                cache[t] = ""
        return cache[t]

    for src in sources:
        r = module_refs(repo, base, src)
        for t in tests:
            if "go_dir" in r:
                if not t.endswith(".go"):
                    continue
                if os.path.dirname(t) == r["go_dir"] or f'"{r["import"]}"' in body(t):
                    return "yes"
            elif "py" in r:
                if not t.endswith(".py") or not r["py"]:
                    continue
                name = r["py"]
                pkg, _, leaf = name.rpartition(".")
                b = body(t)
                if re.search(rf"\b(import|from)\s+{re.escape(name)}\b", b) or \
                        (pkg and re.search(rf"\bfrom\s+{re.escape(pkg)}\s+import\s+[^\n]*\b{re.escape(leaf)}\b", b)):
                    return "yes"
            else:
                if re.search(rf"""['"][./][^'"]*/{re.escape(r["js"])}(\.[cm]?[jt]sx?)?['"]""", body(t)):
                    return "yes"
    return "no"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("repo")
    ap.add_argument("--max", type=int, default=0, help="stop after N candidates (0: all)")
    ap.add_argument("--since", default="2.years", help="git --since, e.g. 2.years; '' for all history")
    ap.add_argument("--hard", action="store_true", help="the harder set's size and spread rule (see above)")
    ap.add_argument("--cutoff", default="", help="YYYY-MM-DD: only work started on or after that day (see above)")
    ap.add_argument("--exclude", action="append", default=[], help="leave out this commit (a prefix); repeatable")
    a = ap.parse_args()
    if a.cutoff:
        a.since = a.cutoff + "T00:00:00Z"
    test_re = test_file_regex()
    url = git(a.repo, "remote", "get-url", "origin").strip() if git(a.repo, "remote").strip() else os.path.abspath(a.repo)
    log = ["log", "--no-merges", "--format=%H%x09%P%x09%s"] + ([f"--since={a.since}"] if a.since else []) + ["HEAD"]
    found = 0; held = []
    for row in git(a.repo, *log).splitlines():
        sha, parents, subject = row.split("\t", 2)
        if not parents or BUMP_SUBJECT.search(subject) or any(sha.startswith(x) for x in a.exclude):
            continue
        files, lines = numstat(a.repo, sha)
        lo_f, hi_f, lo_l, hi_l = (3, 20, 60, 800) if a.hard else (2, 8, 0, 300)
        if not lo_f <= len(files) <= hi_f or not lo_l <= lines <= hi_l or any(DEP_FILES.search(f) for f in files):
            continue
        tests = [f for f in files if test_re.search(f)]
        source = [f for f in files if f not in tests and f.endswith(SOURCE_EXT) and not NOT_SOURCE.search(f)]
        if not tests or not source:
            continue
        line = {"repo": url, "clone": os.path.abspath(a.repo), "commit": sha, "base": parents.split()[0], "subject": subject,
                "files": files, "test_files": tests, "lines": lines}
        if a.cutoff:
            line["started"] = started(a.repo, sha, subject)
            if line["started"] < a.cutoff:   # "" too: a pull request that cannot be read
                continue
        if a.hard:
            dirs = sorted({os.path.dirname(f) for f in source})
            if len(dirs) < 2 and len(source) < 3:
                continue
            line["source_dirs"] = dirs
            line["cross"] = cross_ref(a.repo, line["base"], source, set(files), test_re)
            held.append(line)
        else:
            print(json.dumps(line), flush=True)
        found += 1
        if a.max and found >= a.max:
            break
    for line in sorted(held, key=lambda x: x["cross"] != "yes"):   # stable: newest first within each
        print(json.dumps(line), flush=True)
    print(f"{found} candidates", file=sys.stderr)


if __name__ == "__main__":
    main()
