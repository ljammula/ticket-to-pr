#!/usr/bin/env python3
"""Mine candidate eval tasks from a repo's history: one JSON line per commit that changes code and
its tests together, small enough for one ticket.

  eval/mine.py <repo-clone> [--max N] [--since 2y]

A candidate is a non-merge commit that touches 2-8 files and at most 300 changed lines, with at
least one test file (the kit's own TEST_FILE rule, local/lib/guard.sh) and at least one non-test
source file, and is not docs- or CI-only, nor a dependency bump. Newest first. Each line holds
repo, clone (this clone's path, for prepare.sh), commit, base (first parent), subject, files,
test_files, lines.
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("repo")
    ap.add_argument("--max", type=int, default=0, help="stop after N candidates (0: all)")
    ap.add_argument("--since", default="2.years", help="git --since, e.g. 2.years; '' for all history")
    a = ap.parse_args()
    test_re = test_file_regex()
    url = git(a.repo, "remote", "get-url", "origin").strip() if git(a.repo, "remote").strip() else os.path.abspath(a.repo)
    log = ["log", "--no-merges", "--format=%H%x09%P%x09%s"] + ([f"--since={a.since}"] if a.since else []) + ["HEAD"]
    found = 0
    for row in git(a.repo, *log).splitlines():
        sha, parents, subject = row.split("\t", 2)
        if not parents or BUMP_SUBJECT.search(subject):
            continue
        files, lines = numstat(a.repo, sha)
        if not 2 <= len(files) <= 8 or lines > 300 or any(DEP_FILES.search(f) for f in files):
            continue
        tests = [f for f in files if test_re.search(f)]
        source = [f for f in files if f not in tests and f.endswith(SOURCE_EXT) and not NOT_SOURCE.search(f)]
        if not tests or not source:
            continue
        print(json.dumps({"repo": url, "clone": os.path.abspath(a.repo), "commit": sha, "base": parents.split()[0], "subject": subject,
                          "files": files, "test_files": tests, "lines": lines}), flush=True)
        found += 1
        if a.max and found >= a.max:
            break
    print(f"{found} candidates", file=sys.stderr)


if __name__ == "__main__":
    main()
