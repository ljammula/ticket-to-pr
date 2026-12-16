#!/usr/bin/env python3
"""Pair the factory and the bare agent on the same tasks and say how sure we can be of the gap.

  eval/compare.py [--a factory] [--b bare] [--margin 0.10] [--runs DIR]... <task-dir>...

Reads each task's scores.tsv (eval/score.sh). An arm's rows are those labelled with the arm
(`factory`) or a trial of it (`factory#1`, `factory#2`...); the latest row per label counts, so a
rescore replaces a trial. A task passes for an arm when a strict majority of its trials passed
(2 of 3; 1 of 1); its pass@1 is the share of its trials that passed. A task counts only when both
arms were scored.

Prints the per-task table, then: each arm's majority pass rate with its Wilson 95% interval and its
mean pass@1, the paired difference (a - b) on the majority outcome with Newcombe's interval for
paired proportions and on pass@1 with a paired bootstrap over tasks, the exact McNemar test on the
discordant tasks, median minutes per arm (one decimal), median diff size, and the model each arm
ran. With --margin M (fixed before the run: pre-register it) it says whether a is non-inferior to
b: the lower end of Newcombe's interval is above -M.

--runs DIR (a TP_HOME/runs folder; repeatable) lists the gates' catches per task from each factory
run's result.tsv: a gate that failed once and passed on the retry, a gate that failed twice, the
guard's refusals, red on base's blocks and warnings. result.tsv does not say why a gate failed:
read that run's gate.log before calling one a catch (an infrastructure failure is not).
"""
import argparse
import csv
import glob
import math
import os
import random
import statistics
import sys


def trials(task_dir, arm):
    """The arm's trials on a task: the latest row of each label that is `arm` or `arm#<n>`."""
    path = os.path.join(task_dir, "scores.tsv")
    if not os.path.exists(path):
        return []
    by_label = {}
    with open(path) as fh:
        for r in csv.DictReader(fh, delimiter="\t"):
            if r["label"] == arm or r["label"].startswith(arm + "#"):
                by_label[r["label"]] = r
    return [by_label[k] for k in sorted(by_label)]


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


def newcombe_paired(both, only_a, only_b, neither):
    """95% interval of p(a) - p(b) for paired binary outcomes: Newcombe (1998), method 10 (each
    margin's Wilson interval, combined through the phi correlation of the pairs)."""
    n = both + only_a + only_b + neither
    p1, p2 = (both + only_a) / n, (both + only_b) / n
    l1, u1 = wilson(both + only_a, n)
    l2, u2 = wilson(both + only_b, n)
    margins = (both + only_a) * (only_b + neither) * (both + only_b) * (only_a + neither)
    phi = (both * neither - only_a * only_b) / math.sqrt(margins) if margins else 0.0
    d = p1 - p2
    lo = d - math.sqrt(max(0.0, (p1 - l1) ** 2 - 2 * phi * (p1 - l1) * (u2 - p2) + (u2 - p2) ** 2))
    hi = d + math.sqrt(max(0.0, (u1 - p1) ** 2 - 2 * phi * (u1 - p1) * (p2 - l2) + (p2 - l2) ** 2))
    return max(-1.0, lo), min(1.0, hi)


def bootstrap_mean(diffs, reps=10000, seed=1):
    """Percentile 95% interval of the mean of per-task differences, resampling tasks (paired)."""
    rng = random.Random(seed)  # fixed: the same scores print the same interval
    n = len(diffs)
    means = sorted(sum(rng.choice(diffs) for _ in range(n)) / n for _ in range(reps))
    return means[int(0.025 * reps)], means[int(0.975 * reps) - 1]


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def models(rs):
    return ", ".join(sorted({(r.get("model") or "unknown") for r in rs}))


def med(xs):
    xs = [x for x in xs if x is not None]
    return f"{statistics.median(xs):.1f}" if xs else "-"


class Arm:
    """One arm on one task: its trials, its majority outcome and its pass@1."""

    def __init__(self, rows):
        self.rows = rows
        self.n = len(rows)
        self.passes = sum(r["status"] == "pass" for r in rows)
        self.majority = int(self.passes * 2 > self.n)
        self.pass1 = self.passes / self.n

    def cell(self):
        if self.n == 1:
            return self.rows[0]["status"]
        return f"{self.passes}/{self.n} {'pass' if self.majority else 'fail'}"

    def median(self, key):
        return med(num(r.get(key)) for r in self.rows)


def catches(run_dirs, tasks):
    """Per task: [(run folder, what the factory's checks did)], from each run's result.tsv."""
    out = {t: [] for t in tasks}
    for d in run_dirs:
        for path in sorted(glob.glob(os.path.join(d, "*", "result.tsv"))):
            with open(path) as fh:
                r = dict(line.rstrip("\n").split("\t", 1) for line in fh if "\t" in line)
            if r.get("ticket") not in out:
                continue
            res, att, red = r.get("result", ""), r.get("attempts", "1"), r.get("red_on_base", "")
            what = []
            if res in ("pass", "warn", "block") and att == "2":
                what.append("gate failed on attempt 1, passed on the retry")
            elif res == "fail:gate":
                what.append("gate failed twice: no PR")
            elif res == "fail:guard":
                what.append("guard refused the change")
            if res == "block":
                what.append(f"red on base blocked it ({red})")
            elif res == "warn":
                what.append(f"red on base warned ({red})")
            if what:
                out[r["ticket"]].append((os.path.basename(os.path.dirname(path)), "; ".join(what)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--a", default="factory", help="first arm's label (default factory)")
    ap.add_argument("--b", default="bare", help="second arm's label (default bare)")
    ap.add_argument("--margin", type=float, help="non-inferiority margin for a - b, e.g. 0.10; fix it before the run")
    ap.add_argument("--runs", action="append", default=[], help="a TP_HOME/runs folder: list the gates' catches per task")
    ap.add_argument("tasks", nargs="+")
    o = ap.parse_args()

    rows, missing = [], []
    for t in o.tasks:
        name = os.path.basename(os.path.normpath(t))
        a, b = trials(t, o.a), trials(t, o.b)
        (rows if a and b else missing).append((name, Arm(a) if a else None, Arm(b) if b else None))

    w = max([len(r[0]) for r in rows + missing] + [4])
    c = max(len(o.a), len(o.b), 10)
    print(f"{'task':<{w}}  {o.a:>{c}}  {o.b:>{c}}  {'min a':>6} {'min b':>6}  {'lines a':>7} {'lines b':>7}")
    for name, a, b in rows:
        print(f"{name:<{w}}  {a.cell():>{c}}  {b.cell():>{c}}  {a.median('minutes'):>6} {b.median('minutes'):>6}  "
              f"{a.median('lines'):>7} {b.median('lines'):>7}")
    for name, a, b in missing:
        print(f"{name:<{w}}  {a.cell() if a else '-':>{c}}  {b.cell() if b else '-':>{c}}  not paired: an arm is not scored")

    n = len(rows)
    print()
    if n == 0:
        print("No task has both arms scored: nothing to compare.")
        return 1
    pairs = [(a.majority, b.majority) for _, a, b in rows]
    pa, pb = sum(x for x, _ in pairs), sum(y for _, y in pairs)
    both = sum(1 for x, y in pairs if x and y)
    only_a = sum(1 for x, y in pairs if x and not y)
    only_b = sum(1 for x, y in pairs if y and not x)
    neither = n - both - only_a - only_b
    per = {arm: sorted({x[i].n for x in rows}) for arm, i in ((o.a, 1), (o.b, 2))}
    print(f"paired tasks        {n}   trials per task: {o.a} {per[o.a]}, {o.b} {per[o.b]} (a task passes on a strict majority)")
    for arm, k, i in ((o.a, pa, 1), (o.b, pb, 2)):
        lo, hi = wilson(k, n)
        p1 = statistics.mean(x[i].pass1 for x in rows)
        print(f"pass rate {arm:<9} {k}/{n} = {k / n:.0%}   Wilson 95% [{lo:.0%}, {hi:.0%}];  mean pass@1 {p1:.0%}")
    nl, nh = newcombe_paired(both, only_a, only_b, neither)
    print(f"difference          {(pa - pb) / n:+.0%}   95% [{nl:+.0%}, {nh:+.0%}]  "
          f"({o.a} - {o.b}, majority outcome; Newcombe, paired)")
    diffs = [round(a.pass1 - b.pass1, 9) for _, a, b in rows]   # 2/3 - 1/3 - 1/3 is 0, not -0
    bl, bh = bootstrap_mean(diffs)
    print(f"difference pass@1   {round(statistics.mean(diffs), 9) + 0.0:+.0%}   95% [{bl:+.0%}, {bh:+.0%}]  (paired bootstrap over tasks"
          f"{'; no task differs, so it is a point: read the interval above' if bl == bh else ''})")
    if o.margin is not None:
        verdict = "yes" if nl > -o.margin else "not shown"
        print(f"non-inferior        {verdict}: margin {o.margin:.0%}; Newcombe's lower end {nl:+.0%} "
              f"{'is above' if nl > -o.margin else 'is not above'} {-o.margin:+.0%}")
    else:
        print("non-inferior        no --margin given: fix one before the run, then read the lower end above against it")
    print(f"discordant tasks    {only_a} only {o.a}, {only_b} only {o.b};  McNemar exact p = {mcnemar_exact(only_a, only_b):.3f}")
    for arm, i in ((o.a, 1), (o.b, 2)):
        r = [row for x in rows for row in x[i].rows]
        print(f"{arm:<19} median {med(num(x.get('minutes')) for x in r)} min, "
              f"median diff {med(num(x.get('lines')) for x in r)} lines in {med(num(x.get('files')) for x in r)} files; "
              f"model {models(r)}")

    if o.runs:
        print()
        print("gate catches (from result.tsv; read each run's gate.log: an infrastructure failure is no catch)")
        found = catches(o.runs, [name for name, _, _ in rows + missing])
        for name in sorted(found):
            for run, what in found[name]:
                print(f"  {name:<{w}}  {run}: {what}")
        if not any(found.values()):
            print("  none")

    # Say plainly when the numbers cannot carry a conclusion.
    notes = []
    if only_a + only_b < 6:
        notes.append(f"with {only_a + only_b} discordant tasks no result can reach p < 0.05 "
                     "(the exact test needs at least 6, all one way)")
    if n < 30:
        notes.append(f"n = {n} tasks is too small to conclude anything; the intervals above say how wide the doubt is")
    ma = models(row for x in rows for row in x[1].rows)
    mb = models(row for x in rows for row in x[2].rows)
    if "unknown" in ma or "unknown" in mb:
        notes.append("an arm's model is not recorded (EVAL_MODEL when scoring): the arms may not be comparable")
    elif ma != mb:
        notes.append(f"the arms ran different models ({ma} against {mb}): the gap may be the model's")
    if any(r["status"] == "suspect" for x in rows for arm in x[1:] for r in arm.rows):
        notes.append("a row is suspect (the arm's code reaches into pytest): it counts as a fail until a person reads its diff")
    if notes:
        print()
        for s in notes:
            print(f"NOTE: {s}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
