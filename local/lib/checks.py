"""A check that --learn drafts for scripts/check-repo.sh: put together, and proven on the PRs' own code.

learncheck.sh runs the draft in a box on the commits plan() names; judge() reads what it printed there.
"""
import base64
import json
import re
import subprocess
from collections import Counter
from pathlib import Path

import learn

PATH = "scripts/check-repo.sh"
COMMITS = 10   # of one PR, its newest
MARK = "# ticket-to-pr --learn adds checks above this line."
HEAD = """#!/usr/bin/env bash
# This repo's own checks, which its gate runs: one line for each violation, file:line: what to write instead.
cd "$(dirname "$0")/.." || exit 1
st=0
"""
# The checks that were there run as a process of their own, so nothing in them (an exit, a trap, set -e) can skip
# the new one, and their exit status stays as it was.
BESIDE = """
# Checks from ticket-to-pr --learn. The checks below them run first, on their own; either can fail the gate.
if [ -z "${CHECK_REPO_REST:-}" ]; then
st=0
CHECK_REPO_REST=1 "$(dirname "$0")/$(basename "$0")" "$@" || st=$?
cd "$(dirname "$0")/.." || exit 1
"""


def script(rule, code, old=""):
    """check-repo.sh with the check in it: a new file, or the old one with nothing of it changed."""
    block = f'\n{rule.replace("- ", "# ", 1)}\n(\nset +efu +o pipefail\n{code.strip(chr(10))}\n\n) || {{ new=$?; [ "$st" != 0 ] || st=$new; }}\n\n'
    if not old:
        return f'{HEAD}{block}{MARK}\nexit "$st"\n'
    if old.count(f"\n{MARK}\n") == 1:
        before, after = old.split(f"\n{MARK}\n")
        return f"{before.rstrip(chr(10))}\n{block}{MARK}\n{after}"
    first, _, rest = old.partition("\n")
    return f'{first}\n{BESIDE}{block}{MARK}\nexit "$st"\nfi\n\n{rest}'


def parses(text):
    done = subprocess.run(["bash", "-n"], input=text.encode(), capture_output=True, check=False)
    return done.returncode == 0 and not done.stderr


def code_problem(code):
    if not isinstance(code, str) or not code.strip() or len(code) > 4000:
        return "expected a script of at most 4,000 characters"
    if any(learn.safe(line) != line for line in code.replace("\t", " ").split("\n")):
        return "control or invisible character"
    if "<<" in code or MARK in code:   # an unfinished here-document would swallow what follows it
        return "here-documents and here-strings are not taken"
    if not parses(code):
        return "bash cannot read it"


def old_script(repo, base):
    return subprocess.run(["git", "-C", repo, "show", f"{base}:{PATH}"], capture_output=True, check=False).stdout.decode()


def commit_of(repo, name):
    found = subprocess.run(["git", "-C", repo, "rev-parse", "-q", "--verify", f"{name}^{{commit}}"],
                           capture_output=True, text=True, check=False)
    return found.stdout.strip() if found.returncode == 0 else None


def merge_commits(run):
    with (Path(run) / "pages").open() as pages:
        return {row["number"]: row["merge_commit_sha"] for page in map(json.loads, pages) for row in page if row["merged_at"]}


def lines_of(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True).split()


def patch_id(repo, commit):
    shown = subprocess.check_output(["git", "-C", repo, "diff-tree", "-p", "--root", commit])
    return subprocess.check_output(["git", "-C", repo, "patch-id", "--stable"], input=shown).split()[:1]


def places(repo, pr, merge, said):
    """Where PR <pr> may have had the mistake (<bad>, the commits comments were made on first), where it was
    fixed (its merge), and the code it started from: <fork>, and <before>, main when it was merged."""
    fix = re.fullmatch(r"[0-9a-f]{40,64}", merge or "") and commit_of(repo, merge)
    before, head = fix and commit_of(repo, fix + "^1"), commit_of(repo, f"refs/tp/pr/{pr}")
    fork = before and head and next(iter(subprocess.run(
        ["git", "-C", repo, "merge-base", before, head], capture_output=True, text=True, check=False).stdout.split()), None)
    if not fork:
        return None
    own = lines_of(repo, "rev-list", f"-n{COMMITS}", head, f"^{fork}")
    applied = [patch_id(repo, c) for c in own]
    while before and patch_id(repo, before) in applied:   # a rebase merge: main was before all of the PR's commits
        before = commit_of(repo, before + "^1")
    said = [c for c in said if re.fullmatch(r"[0-9a-f]{40,64}", c) and commit_of(repo, c)]
    bad = [c for c in dict.fromkeys([*said, before, *own]) if c and c != fix]
    return dict(pr=pr, before=before, fix=fix, fork=fork, head=head, bad=bad) if before else None


def load(run, name):
    return json.loads((Path(run) / name).read_bytes())


def drafted(run):
    return next((item for item in load(run, "input.json")["rules"] if item.get("check")), None)


def drop(run, why):
    """The check goes, and its rule stays a rule like the others."""
    context, preview = load(run, "input.json"), load(run, "drops.json")
    for item in context["rules"]:
        if item.pop("check", None):
            learn.dropped(preview, item["id"], item, why, label="Check for rule")
    (Path(run) / "input.json").write_text(json.dumps(context, indent=1))
    (Path(run) / "drops.json").write_text(json.dumps(preview))


def sources(run):
    """The PRs the drafted check's rule cites, for learncheck.sh to fetch."""
    item = drafted(run)
    for pr in sorted({s["pr"] for s in item["sources"]}) if item else []:
        print(pr)


def plan(run, repo, base):
    """Write the commits to run the check on, one a line, and the check; or drop the check."""
    item, merges = drafted(run), merge_commits(run)
    found = []
    for pr in sorted({s["pr"] for s in item["sources"]}):
        quotes = [s["quote"] for s in item["sources"] if s["pr"] == pr]
        said = [e["commit"] for e in load(run, "input.json")["evidence"]
                if e["pr"] == pr and e.get("commit") and any(q in e["text"] for q in quotes)]
        place = places(repo, pr, merges.get(pr), said)
        if not place or not place["bad"]:
            return drop(run, f"PR {pr}'s commits with the mistake and its fix were not found")
        found.append(place)
    commits = dict.fromkeys([base, *(c for p in found for c in (p["before"], p["fix"], p["fork"], *p["bad"]))])
    (Path(run) / "check-plan.json").write_text(json.dumps(found))
    (Path(run) / "check-commits").write_text("".join(c + "\n" for c in commits))
    (Path(run) / "check-new.sh").write_text(script(item["rule"], item["check"]))
    (Path(run) / "check-old.sh").write_text(old_script(repo, base) or "#!/bin/sh\n")
    (Path(run) / "check-whole.sh").write_text(whole(repo, base, item))


def key(line):
    return re.sub(r"line [0-9]+", "line N", re.sub(r":[0-9]+(:[0-9]+)?: ", ": ", line, count=1))   # the gate's new_issues


def named(line):
    """The file a violation names, as in src/a.go:3: text."""
    match = re.match(r"(?:\./)?([^:]+):(?:[0-9]+:){0,2} *\S", line)
    return match and match.group(1)


def outcomes(run):
    """{commit, or old or whole: (lines, problem)} from what the box printed."""
    found = {}
    for row in (Path(run) / "check.log").read_text(errors="replace").splitlines():
        match = re.fullmatch(r"TP-CHECK ([0-9a-f]{40,64}|old|whole) ([0-9]+) ([01]) ([A-Za-z0-9+/=]*)", row)
        if not match:
            continue
        commit, status, changed = match.group(1), int(match.group(2)), match.group(3)
        text = base64.b64decode(match.group(4)).decode(errors="replace")
        why = None
        if changed == "1":
            why = "it changes files in the repo"
        elif status in (124, 137):
            why = "it ran past its time limit"
        elif status in (126, 127):
            why = f"it could not run (exit {status})"
        elif status and not text.strip():
            why = "it fails and prints nothing"
        found[commit] = ([line for line in text.splitlines() if line.strip()] if status else [], why)
    return found


def fresh(lines, before):
    left = Counter(map(key, before))
    for line in lines:
        if left[key(line)] > 0:
            left[key(line)] -= 1
        else:
            yield line


def touched(repo, old, new):
    return subprocess.check_output(["git", "-C", repo, "diff", "-z", "--name-only", "--no-renames", old, new]).decode(errors="replace").split("\0")


def seen_in(place, found, repo):
    """(commit, line) where the check flags PR <place>'s own mistake: a line that the PR as merged does not have, in
    a file the PR changed, and that it brought itself or took out of main. What main fixed meanwhile is not its."""
    fixed, was, forked = ([key(line) for line in found[place[k]][0]] for k in ("fix", "before", "fork"))
    files = {*touched(repo, place["before"], place["fix"]), *touched(repo, place["fork"], place["head"])}
    for commit in place["bad"]:
        for line in fresh(found[commit][0], found[place["fix"]][0]):
            its = forked.count(key(line)) < [key(x) for x in found[commit][0]].count(key(line)) or was.count(key(line)) > fixed.count(key(line))
            if its and named(line) in files and learn.tracked(repo, commit, named(line)):
                return commit, line
    return None


def fits(found, today):
    """Why the check does not work in check-repo.sh, as a tracked file beside what was there, or nothing."""
    for name in ("old", "whole"):
        why = found[name][1] if name in found else "the test did not finish (see check.log)"
        if why:
            return f"with the checks that are there: {why}"
    if Counter(map(key, found["whole"][0])) != Counter(map(key, found["old"][0] + today)):
        return f"{PATH} does not print the same with it, beside the checks that are there"


def judge(run, repo, base):
    """Keep the check only if the gate would have stopped each PR's mistake and passed its fix."""
    found = outcomes(run)
    for commit in (Path(run) / "check-commits").read_text().split():
        why = found[commit][1] if commit in found else "its test did not finish (see check.log)"
        if why:
            return drop(run, why)
    proof = []
    for place in load(run, "check-plan.json"):
        flagged = next(fresh(found[place["fix"]][0], found[place["before"]][0]), None)
        if flagged:
            return drop(run, f"it flags its own text in {PATH}" if named(flagged) == PATH else f"it flags the code that fixed the mistake in PR {place['pr']}: {learn.safe(flagged)[:200]}")
        hit = seen_in(place, found, repo)
        if not hit:
            return drop(run, f"it misses the mistake in PR {place['pr']}")
        proof.append(dict(pr=place["pr"], commit=hit[0], line=learn.safe(hit[1])[:300], fix=place["fix"]))
    today = found[base][0]
    for line in today:
        if not named(line) or not learn.tracked(repo, base, named(line)):
            return drop(run, f"it flags its own text in {PATH}" if named(line) == PATH else
                        f"it prints a line that names no file of the repo: {learn.safe(line)[:200]}")
    if (why := fits(found, today)):
        return drop(run, why)
    context = load(run, "input.json")
    for item in context["rules"]:
        if item.get("check"):
            item.update(proof=proof, today=[learn.safe(line)[:300] for line in today[:20]], violations=len(today))
    (Path(run) / "input.json").write_text(json.dumps(context, indent=1))
    print(f"Check for rule {drafted(run)['id']}: it flags the mistake in {' and '.join('PR %d' % p['pr'] for p in proof)}, and nothing new in the fix")


def whole(repo, base, item):
    return script(item["rule"], item["check"], old_script(repo, base))


def save(run, repo, base, item, text):
    """check.json for the PR's text, and the patch and tree with the new check-repo.sh."""
    learn.patch(run, repo, base, {PATH: ("100755", whole(repo, base, item).encode())}, "check-tree", "check-pending.patch")
    (Path(run) / "check.json").write_text(json.dumps(dict(
        rule=item["rule"], text=text, prs=[s["pr"] for s in item["sources"]],
        **{k: item[k] for k in ("proof", "today", "violations")})))


def off(repo, base):
    """Why this repo gets rules only, or nothing."""
    def show(path):
        done = subprocess.run(["git", "-C", repo, "show", f"{base}:{path}"], capture_output=True, check=False)
        return done.stdout.decode(errors="replace") if done.returncode == 0 else None
    gate, old = show("scripts/check.sh"), show(PATH)
    if gate is None:
        why = "the gate, scripts/check.sh, is not in git (a local kit)"
    elif not re.search(r"^[ \t]*repo_check\b(?!\(\))", gate, re.M):
        why = f"scripts/check.sh has no step for {PATH} (the Go and Python gates have one)"
    elif old is not None and not (
            learn.tracked(repo, base, PATH) and "\ufffd" not in old and re.match(r"#!\s*/(?:\S*/env\s+(?:-S\s+)?|\S*/)bash\b.*\n", old)):
        why = f"{PATH} is not a bash script"
    else:
        return
    print(why)
