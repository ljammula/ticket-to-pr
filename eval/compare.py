#!/usr/bin/env python3
"""Pair the factory and the bare agent on the same tasks and say how sure we can be of the gap.

  eval/compare.py [--a factory] [--b bare] <task-dir>...

Reads each task's scores.tsv (eval/score.sh) and takes the latest row per arm label. A task counts
only when both arms were scored. Prints the per-task table, then: each arm's pass rate with its
Wilson 95% interval, the exact McNemar test on the discordant pairs (the tasks one arm passed and
the other failed: the only ones that carry information about the difference), the difference with
an interval only when there are enough discordant pairs for one to mean anything, median minutes
per arm (one decimal), median diff size, and the model each arm ran.
"""
import argparse
import csv
import math
import os
import statistics
import sys


def latest(task_dir, label):
    path = os.path.join(task_dir, "scores.tsv")
    if not os.path.exists(path):
        return None
    rows = [r for r in csv.DictReader(open(path), delimiter="\t") if r["label"] == label]
    return rows[-1] if rows else None


def mcnemar_exact(b, c):
    """Two-sided exact McNemar p-value: a binomial test of b successes in b + c trials at 1/2."""
    n = b + c
    if n == 0:
        return 1.0
    tail = sum(math.comb(n, i) for i in range(min(b, c) + 1)) / 2 ** n
    return min(1.0, 2 * tail)


def wilson(k, n, z=1.96):
    """Wilson score 95% interval of a proportion k/n: sound at small n and at 0 or n, where the
    usual interval collapses to a point."""
    if n == 0:
        return 0.0, 1.0
    p = k / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return max(0.0, centre - half), min(1.0, centre + half)


MIN_DISCORDANT = 6  # below this the exact test cannot reach p < 0.05, and no interval means much


def diff_interval(only_a, only_b, n):
    """95% interval of pass_rate(a) - pass_rate(b) given the discordant pairs: Wilson on the share
    of them arm a won, scaled to all n tasks. None when there are too few to say anything."""
    d = only_a + only_b
    if d < MIN_DISCORDANT:
        return None
    lo, hi = wilson(only_a, d)
    return (2 * lo - 1) * d / n, (2 * hi - 1) * d / n


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def mins(row):
    m = num(row.get("minutes"))
    return "-" if m is None else f"{m:.1f}"


def models(rs):
    return ", ".join(sorted({(r.get("model") or "unknown") for r in rs}))


def med(xs):
    xs = [x for x in xs if x is not None]
    return f"{statistics.median(xs):.1f}" if xs else "-"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--a", default="factory", help="first arm's label (default factory)")
    ap.add_argument("--b", default="bare", help="second arm's label (default bare)")
    ap.add_argument("tasks", nargs="+")
    o = ap.parse_args()

    rows, missing = [], []
    for t in o.tasks:
        a, b = latest(t, o.a), latest(t, o.b)
        (rows if a and b else missing).append((os.path.basename(os.path.normpath(t)), a, b))

    w = max([len(r[0]) for r in rows + missing] + [4])
    c = max(len(o.a), len(o.b), 10)
    print(f"{'task':<{w}}  {o.a:>{c}}  {o.b:>{c}}  {'min a':>6} {'min b':>6}  {'lines a':>7} {'lines b':>7}")
    for name, a, b in rows:
        print(f"{name:<{w}}  {a['status']:>{c}}  {b['status']:>{c}}  {mins(a):>6} {mins(b):>6}  {a['lines']:>7} {b['lines']:>7}")
    for name, a, b in missing:
        print(f"{name:<{w}}  {a['status'] if a else '-':>{c}}  {b['status'] if b else '-':>{c}}  not paired: an arm is not scored")

    n = len(rows)
    print()
    if n == 0:
        print("No task has both arms scored: nothing to compare.")
        return 1
    pairs = [(int(a["status"] == "pass"), int(b["status"] == "pass")) for _, a, b in rows]
    pa, pb = sum(x for x, _ in pairs), sum(y for _, y in pairs)
    only_a = sum(1 for x, y in pairs if x and not y)
    only_b = sum(1 for x, y in pairs if y and not x)
    p = mcnemar_exact(only_a, only_b)
    print(f"paired tasks        {n}")
    for arm, k in ((o.a, pa), (o.b, pb)):
        lo, hi = wilson(k, n)
        print(f"pass rate {arm:<9} {k}/{n} = {k / n:.0%}   Wilson 95% interval [{lo:.0%}, {hi:.0%}]")
    di = diff_interval(only_a, only_b, n)
    if di:
        print(f"difference          {(pa - pb) / n:+.0%}   95% interval [{di[0]:+.0%}, {di[1]:+.0%}] (from the discordant pairs)")
    else:
        print(f"difference          {(pa - pb) / n:+.0%}   no interval: {only_a + only_b} discordant pair(s) are too few for one to mean anything")
    print(f"discordant pairs    {only_a} only {o.a}, {only_b} only {o.b};  McNemar exact p = {p:.3f}")
    for arm, idx in ((o.a, 1), (o.b, 2)):
        r = [x[idx] for x in rows]
        print(f"{arm:<19} median {med(num(x['minutes']) for x in r)} min, "
              f"median diff {med(num(x['lines']) for x in r)} lines in {med(num(x['files']) for x in r)} files; "
              f"model {models(r)}")

    # Say plainly when the numbers cannot carry a conclusion.
    notes = []
    if only_a + only_b < MIN_DISCORDANT:
        notes.append(f"with {only_a + only_b} discordant pairs no result can reach p < 0.05 "
                     f"(the exact test needs at least {MIN_DISCORDANT}, all one way)")
    if n < 30:
        notes.append(f"n = {n} tasks is too small to conclude anything; read each arm's interval above for how "
                     "wide the doubt is: the difference between arms is wider still")
    ma, mb = models(x[1] for x in rows), models(x[2] for x in rows)
    if "unknown" in ma or "unknown" in mb:
        notes.append("an arm's model is not recorded (EVAL_MODEL when scoring): the arms may not be comparable")
    elif ma != mb:
        notes.append(f"the arms ran different models ({ma} against {mb}): the gap may be the model's")
    if notes:
        print()
        for s in notes:
            print(f"NOTE: {s}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
