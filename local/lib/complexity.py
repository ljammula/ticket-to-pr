#!/usr/bin/env python3
"""Complexity of the files a change touched, before and after, as markdown for the PR body.

Run in the box, in the work tree, after the commit:  python3 complexity.py <base commit>
Go: gocyclo. Python: radon (on Python 3.13, so newer syntax parses). Tests and generated code are
left out. Deleted files count (removing code shows); a renamed file counts as deleted plus added. Prints nothing when the change
touches no Go or Python source; prints one line saying why when a tool cannot run.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

GOCYCLO = "github.com/fzipp/gocyclo/cmd/gocyclo@v0.6.0"
RADON = "radon==6.0.1"
RUFF = "ruff==0.14.10"
# The rules SlopCodeBench (github.com/SprocketLab/slop-code-bench, MIT) weights 4 of 5 on its slop
# scale: dead or commented-out code, blind excepts, debuggers, blanket noqa, likely bugs, complexity.
SLOP_RULES = ["ERA", "BLE", "B", "T10", "E722", "F", "PLE", "PGH", "C90"]
HIGH, VERY_HIGH = 10, 15
SKIP = re.compile(r"(^|/)(gen|vendor|node_modules|testdata|tests?)/|_test\.go$|(^|/)test_[^/]*\.py$|_test\.py$|\.pb\.go$")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def snapshot(rev, files, dest):
    """Write each file as it is at rev (None: the work tree) under dest; skip files absent there."""
    for f in files:
        try:
            data = git("show", f"{rev}:{f}") if rev else open(f, encoding="utf-8").read()
        except (subprocess.CalledProcessError, FileNotFoundError):
            continue
        path = os.path.join(dest, f)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as out:
            out.write(data)


def go_scores(root):
    out = subprocess.run(["go", "run", GOCYCLO, "."], cwd=root, capture_output=True, text=True)
    if out.returncode not in (0, 1) and not out.stdout:
        raise RuntimeError(out.stderr.strip().splitlines()[-1] if out.stderr.strip() else "gocyclo failed")
    scores = {}
    for line in out.stdout.splitlines():  # "<n> <package> <function> <file>:<line>:<col>"
        parts = line.split()
        if len(parts) >= 4:
            scores[(parts[3].rsplit(":", 2)[0], parts[2])] = int(parts[0])
    return scores


def py_scores(root):
    out = subprocess.run(["uvx", "--quiet", "--python", "3.13", "--from", RADON, "radon", "cc", "-j", "."], cwd=root,
                         capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip().splitlines()[-1] if out.stderr.strip() else "radon failed")
    scores = {}
    for path, blocks in json.loads(out.stdout or "{}").items():
        if not isinstance(blocks, list):
            continue
        for b in blocks:
            if b.get("type") in ("function", "method"):
                name = f"{b['classname']}.{b['name']}" if b.get("classname") else b["name"]
                scores[(os.path.normpath(path), name)] = b["complexity"]
    return scores


def slop_count(root):
    """Findings of SLOP_RULES under root (ruff, isolated from the repo's own settings)."""
    args = ["uvx", "--quiet", RUFF, "check", "--isolated", "--exit-zero", "--output-format", "json"]
    for rule in SLOP_RULES:
        args += ["--select", rule]
    out = subprocess.run([*args, "."], cwd=root, capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip().splitlines()[-1] if out.stderr.strip() else "ruff failed")
    return len(json.loads(out.stdout or "[]"))


def summary(scores):
    vals = list(scores.values())
    avg = sum(vals) / len(vals) if vals else 0.0
    return avg, sum(v > HIGH for v in vals), sum(v > VERY_HIGH for v in vals)


def main():
    base = sys.argv[1]
    changed = [f for f in git("diff", "--name-only", "--no-renames", "--diff-filter=AMD", base, "HEAD").splitlines()
               if f.endswith((".go", ".py")) and not SKIP.search(f)]
    if not changed:
        return
    rows, raised, slop = [], [], ""
    for ext, scorer, tool in ((".go", go_scores, "gocyclo"), (".py", py_scores, "radon")):
        files = [f for f in changed if f.endswith(ext)]
        if not files:
            continue
        tmp = tempfile.mkdtemp()
        try:
            before, after = os.path.join(tmp, "before"), os.path.join(tmp, "after")
            for d in (before, after):
                os.makedirs(d)
            if ext == ".go":  # gocyclo parses files only; a go.mod keeps "go run" out of the repo's module
                for d in (before, after):
                    open(os.path.join(d, "go.mod"), "w").write("module snapshot\n")
            snapshot(base, files, before)
            snapshot(None, files, after)
            old, new = scorer(before), scorer(after)
            if ext == ".py":
                try:
                    slop = f"\nSlopCodeBench's heaviest ruff rules ({', '.join(SLOP_RULES)}) in these files: {slop_count(before)} → {slop_count(after)} findings."
                except Exception as e:  # noqa: BLE001
                    slop = f"\nSlopCodeBench's ruff rules: not measured, {str(e).rstrip('.')}."
        except Exception as e:  # noqa: BLE001 - one line in the PR body is enough
            print(f"Complexity ({tool}): not measured, {str(e).rstrip('.')}.")
            continue
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
        (oa, oh, ov), (na, nh, nv) = summary(old), summary(new)
        rows.append(f"| {tool} ({len(files)} file{'s' if len(files) > 1 else ''}) | {oa:.1f} → {na:.1f} | {oh} → {nh} | {ov} → {nv} |")
        for key, n in sorted(new.items(), key=lambda kv: -kv[1]):
            o = old.get(key)
            if n > HIGH and (o is None or n > o):
                raised.append(f"- `{key[1]}` in `{key[0]}`: {'new, ' if o is None else f'{o} → '}{n}")
    if not rows:
        return
    print(f"Complexity of the changed files (functions over {HIGH} and over {VERY_HIGH}):\n")
    print("| Tool | Average | Over 10 | Over 15 |\n|---|---|---|---|")
    print("\n".join(rows))
    if raised:
        print("\nNew or more complex functions over 10:\n")
        print("\n".join(raised))
    if slop:
        print(slop)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa: BLE001 - the report must never fail a run
        print(f"Complexity: not measured, {str(e).rstrip('.')}.")
