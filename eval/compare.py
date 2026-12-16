#!/usr/bin/env python3
"""Pair the factory and the bare agent on the same tasks and say how sure we can be of the gap.

  eval/compare.py [--a factory] [--b bare] <task-dir>...

Reads each task's scores.tsv (eval/score.sh) and takes the latest row per arm label. A task counts
only when both arms were scored. Prints the per-task table, then: pass rates, the exact McNemar
test on the discordant pairs (the tasks one arm passed and the other failed: the only ones that
carry information about the difference), a bootstrap 95% interval of the pass-rate difference
(resampling tasks), median minutes per arm, and median diff size.
"""
import argparse
import csv
import math
import os
import random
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


def bootstrap_ci(pairs, iters=10000, seed=7):
    """95% percentile interval of pass_rate(a) - pass_rate(b), resampling whole tasks."""
    rng = random.Random(seed)
    n = len(pairs)
    diffs = sorted(sum(a - b for a, b in (rng.choice(pairs) for _ in range(n))) / n for _ in range(iters))
    return diffs[int(0.025 * iters)], diffs[int(0.975 * iters) - 1]


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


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
        print(f"{name:<{w}}  {a['status']:>{c}}  {b['status']:>{c}}  {a['minutes']:>6} {b['minutes']:>6}  {a['lines']:>7} {b['lines']:>7}")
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
    lo, hi = bootstrap_ci(pairs)
    print(f"paired tasks        {n}")
    print(f"pass rate {o.a:<9} {pa}/{n} = {pa / n:.0%}")
    print(f"pass rate {o.b:<9} {pb}/{n} = {pb / n:.0%}")
    print(f"difference          {(pa - pb) / n:+.0%}   bootstrap 95% CI [{lo:+.0%}, {hi:+.0%}]")
    print(f"discordant pairs    {only_a} only {o.a}, {only_b} only {o.b};  McNemar exact p = {p:.3f}")
    for arm, idx in ((o.a, 1), (o.b, 2)):
        r = [x[idx] for x in rows]
        print(f"{arm:<19} median {med(num(x['minutes']) for x in r)} min, "
              f"median diff {med(num(x['lines']) for x in r)} lines in {med(num(x['files']) for x in r)} files")

    # Say plainly when the numbers cannot carry a conclusion.
    notes = []
    if only_a + only_b < 6:
        notes.append(f"with {only_a + only_b} discordant pairs no result can reach p < 0.05 "
                     "(the exact test needs at least 6, all one way)")
    if n < 30:
        notes.append(f"n = {n} tasks is too small to conclude anything; the interval above shows how wide the doubt is")
    if notes:
        print()
        for s in notes:
            print(f"NOTE: {s}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
