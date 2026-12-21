#!/usr/bin/env python3
"""Replay a repo's history to see whether repo facts would point an agent at the right files, before
any model run (stage 0 of the repo-facts memory design). No agent, no network: git only.

  eval/facts_replay.py <repo-clone> [--chain 20] [--history 300] [--budget 1500] [--files 10]
                       [--since 2.years] [--json out.json]

The chain is the newest --chain commits eval/mine.py would accept as tickets, replayed oldest first.
For each one, the facts are what a runner could know before the agent starts, all from git:

- area map: the files the earlier tickets of the chain changed, under up to 8 words of their subject
  (the runner would record them after each passed run);
- co-change pairs: files that changed together in 2 or more of the --history commits before the
  ticket's base, leaving out commits that touch more than 20 files;
- focused tests: test files that changed with a source file in those commits.

It renders the index the agent would see for the ticket (at most 15 lines and --budget tokens, a
token taken as 4 characters), from the subject's words only, and scores it against the files the
commit really changed:

- recall: the share of the commit's changed source files the index names;
- three baselines, each naming at most --files paths, the same as the index: grep (the paths at the
  base whose names share the most words with the subject, what a search by the ticket's words finds
  with no memory), hot (the source files changed most often in the history, with no ticket) and
  recent (the files the latest earlier tickets changed, with no words);
- second file: for commits that change 2 or more source files, whether the co-change pairs of one
  of them name another (a one-place fix is how most misses happened on Dec 17).

The stop rule: the design Doc's (mean recall of 40% or more at the budget), and the index must name
more of the changed files than every baseline does. A list that needs no memory and does as well
means memory adds nothing, whatever its recall.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mine import NOT_SOURCE, SOURCE_EXT, git, test_file_regex  # noqa: E402

STOP = set("""a an and are as at be by can could does don doesn for from fix fixed fixes has have
how if in into is it its make makes may more new not of on or out remove removed should so support
supports than that the their them then there this to too use used uses using was were when where which
while with without add added adds allow allows handle handles update updated updates change changes
changed test tests issue issues pr bug case cases better also all only one two some via work works""".split())
MAX_LINES = 15
MAX_WORDS = 8
BIG_COMMIT = 20


def words(text):
    """Up to MAX_WORDS lowercase words of a subject: letters and digits only, 3 or more long, no
    stopwords, in order (what the design lets a ticket put in the store)."""
    out = []
    for w in re.findall(r"[a-z0-9]+", text.lower()):
        if len(w) >= 3 and w not in STOP and not w.isdigit() and w not in out:
            out.append(w)
    return out[:MAX_WORDS]


def path_words(path):
    return set(re.findall(r"[a-z0-9]+", path.lower()))


def matches(word, pwords):
    return word in pwords or (len(word) >= 4 and any(word in p or (len(p) >= 4 and p in word) for p in pwords))


def is_code(path, test_re):
    return path.endswith(SOURCE_EXT) and not NOT_SOURCE.search(path) or bool(test_re.search(path))


def history(repo, base, n):
    """The --history commits before base (base included), as lists of changed paths."""
    out, cur = [], None
    for row in git(repo, "log", "--no-merges", "--no-renames", "--name-only", "--format=format:@", "-n", str(n), base).splitlines():
        if row == "@":
            cur = []
            out.append(cur)
        elif row and cur is not None:
            cur.append(row)
    return [c for c in out if 0 < len(c) <= BIG_COMMIT]


def cochange(commits, alive, test_re):
    """{file: Counter(partner: commits)} over code files still at the base."""
    pairs = defaultdict(Counter)
    for files in commits:
        fs = sorted({f for f in files if f in alive and is_code(f, test_re)})
        for i, a in enumerate(fs):
            for b in fs[i + 1:]:
                pairs[a][b] += 1
                pairs[b][a] += 1
    return pairs


def render(ticket_words, area, pairs, alive, test_re, budget, max_files):
    """The index lines for a ticket, and the files they name (in order). area: [(words, files)] from
    earlier tickets, newest last."""
    score = Counter()
    why = defaultdict(set)
    for ws, files in area:
        hit = [w for w in ticket_words if w in ws]
        for f in files:
            if hit and f in alive:
                score[f] += len(hit)
                why[f].update(hit)
    lines, named, tokens = [], [], 0

    def add(line, files):
        nonlocal tokens
        cost = (len(line) + 3) // 4
        if len(lines) >= MAX_LINES or tokens + cost > budget:
            return False
        lines.append(line)
        tokens += cost
        for f in files:
            if f not in named and len(named) < max_files:
                named.append(f)
        return True

    seeds = [f for f, _ in sorted(score.items(), key=lambda kv: (-kv[1], kv[0]))]
    for f in seeds[:5]:
        if not add(f"- `{f}`: changed for earlier tickets about {', '.join(sorted(why[f]))}", [f]):
            break
    for f in seeds[:5]:
        src = [p for p, c in pairs.get(f, Counter()).most_common() if c >= 2 and not test_re.search(p)][:2]
        tst = [p for p, c in pairs.get(f, Counter()).most_common() if c >= 2 and test_re.search(p)][:1]
        for p in src:
            add(f"- `{f}` and `{p}` changed together in {pairs[f][p]} commits", [p])
        for p in tst:
            add(f"- tests for `{f}`: `{p}`", [p])
    return lines, named, tokens


def grep_files(ticket_words, alive, test_re, max_files):
    """The baseline: code paths at the base that share the most words with the subject."""
    score = Counter()
    for f in alive:
        if not is_code(f, test_re):
            continue
        pw = path_words(f)
        n = sum(1 for w in ticket_words if matches(w, pw))
        if n:
            score[f] = n
    return [f for f, _ in sorted(score.items(), key=lambda kv: (-kv[1], kv[0]))[:max_files]]


def hot_files(commits, alive, test_re, max_files):
    """The baseline with no ticket at all: the source files changed most often in the history."""
    c = Counter(f for files in commits for f in set(files) if f in alive and is_code(f, test_re) and not test_re.search(f))
    return [f for f, _ in sorted(c.items(), key=lambda kv: (-kv[1], kv[0]))[:max_files]]


def recent_files(area, alive, max_files):
    """The baseline with no words: the files the latest earlier tickets changed, newest first."""
    out = []
    for _, files in reversed(area):
        for f in files:
            if f in alive and f not in out and len(out) < max_files:
                out.append(f)
    return out


def chain(repo, n, since):
    cmd = [sys.executable, os.path.join(HERE, "mine.py"), repo, "--max", str(n), "--since", since]
    rows = [json.loads(x) for x in subprocess.run(cmd, check=True, capture_output=True, text=True).stdout.splitlines() if x.strip()]
    return list(reversed(rows))


def replay(repo, a):
    test_re = test_file_regex()
    rows, area = [], []
    for t in chain(repo, a.chain, a.since):
        base = t["base"]
        alive = set(git(repo, "ls-tree", "-r", "--name-only", base).splitlines())
        src = [f for f in t["files"] if f not in t["test_files"] and is_code(f, test_re) and f in alive]
        tw = words(t["subject"])
        commits = history(repo, base, a.history)
        pairs = cochange(commits, alive, test_re)
        lines, named, tokens = render(tw, area, pairs, alive, test_re, a.budget, a.files)
        grep = grep_files(tw, alive, test_re, a.files)
        hot = hot_files(commits, alive, test_re, a.files)
        recent = recent_files(area, alive, a.files)

        def rec(files):
            return (len([f for f in src if f in files]) / len(src)) if src else None
        second = second_hot = None
        if len(src) >= 2:
            second = any(p in src for f in src for p, c in pairs.get(f, Counter()).items() if p != f and c >= 2)
            second_hot = any(p in src and p != f for f in src for p in hot)
        n_src = sum(1 for f in alive if is_code(f, test_re) and not test_re.search(f))
        rows.append({
            "commit": t["commit"][:12], "subject": t["subject"][:80], "words": tw, "source": src,
            "recall": rec(named), "grep_recall": rec(grep), "hot_recall": rec(hot), "recent_recall": rec(recent),
            "second_file": second, "second_file_hot": second_hot, "source_files": n_src,
            "random_recall": min(1.0, a.files / n_src) if n_src else None, "index_lines": len(lines), "index_tokens": tokens, "named": named,
            "index": lines,
        })
        area.append((set(tw), [f for f in t["files"] if is_code(f, test_re)]))   # it passed: its code files go in the area map
    return rows


def mean(xs):
    xs = [x for x in xs if x is not None]
    return (sum(xs) / len(xs), len(xs)) if xs else (None, 0)


def pct(x):
    return "n/a" if x is None else f"{x:.0%}"


def summary(name, rows, budget, a_files):
    later = rows[1:]   # the first ticket has no earlier tickets, so no area map
    r, n = mean(x["recall"] for x in later)
    g, _ = mean(x["grep_recall"] for x in later)
    h, _ = mean(x["hot_recall"] for x in later)
    rc, _ = mean(x["recent_recall"] for x in later)
    shown = sum(1 for x in later if x["index_lines"])
    sec = [x["second_file"] for x in rows if x["second_file"] is not None]
    sech = [x["second_file_hot"] for x in rows if x["second_file_hot"] is not None]
    rnd, _ = mean(x["random_recall"] for x in later)
    nsrc = rows[-1]["source_files"] if rows else 0
    toks = [x["index_tokens"] for x in later if x["index_lines"]]
    best = max((v for v in (g, h, rc) if v is not None), default=0)
    ok = r is not None and r >= 0.40 and r > best
    out = [
        f"{name}: {len(rows)} tickets replayed oldest first ({n} scored: the first has no earlier tickets)",
        f"  index shown        {shown} of {len(later)} tickets",
        f"  recall             {pct(r)}   (share of changed source files the index names)",
        f"  grep recall        {pct(g)}   (baseline: paths that share the subject's words)",
        f"  hot recall         {pct(h)}   (baseline: the most often changed source files, no ticket)",
        f"  recent recall      {pct(rc)}   (baseline: the latest earlier tickets' files, no words)",
        f"  random recall      {pct(rnd)}   ({a_files} of the repo's {nsrc} source files, picked blind)",
        f"  second file        {sum(sec)} of {len(sec)} multi-file tickets (co-change names another changed file;"
        f" the hot list does on {sum(sech)})",
        f"  index tokens       median {statistics.median(toks) if toks else 0}, max {max(toks) if toks else 0} (budget {budget})",
        f"  stop rule          {'pass' if ok else 'stop'}: needs recall >= 40% at <= {budget} tokens and above every baseline"
        f" (best baseline {pct(best)})",
    ]
    return "\n".join(out), {"tickets": len(rows), "scored": n, "index_shown": shown, "recall": r, "grep_recall": g, "hot_recall": h, "recent_recall": rc,
                           "random_recall": rnd, "source_files": nsrc, "second_file": [sum(sec), len(sec)], "second_file_hot": sum(sech), "stop_rule": "pass" if ok else "stop", "index_tokens_median": statistics.median(toks) if toks else 0}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("repo")
    ap.add_argument("--chain", type=int, default=20, help="tickets: the newest N commits mine.py accepts")
    ap.add_argument("--history", type=int, default=300, help="commits before each base read for co-change pairs")
    ap.add_argument("--budget", type=int, default=1500, help="index tokens (4 characters a token)")
    ap.add_argument("--files", type=int, default=10, help="files the index (and the grep baseline) may name")
    ap.add_argument("--since", default="2.years", help="mine.py --since")
    ap.add_argument("--json", help="write every ticket's row and the summary here")
    a = ap.parse_args()
    rows = replay(a.repo, a)
    name = os.path.basename(os.path.abspath(a.repo))
    text, s = summary(name, rows, a.budget, a.files)
    print(text)
    if a.json:
        with open(a.json, "w") as fh:
            json.dump({"repo": name, "head": git(a.repo, "rev-parse", "--short=12", "HEAD").strip(), "args": vars(a),
                       "summary": s, "tickets": rows}, fh, indent=1)
            fh.write("\n")


if __name__ == "__main__":
    main()
