#!/usr/bin/env python3
"""Pair the factory and the bare agent on the same tasks and say how sure we can be of the gap.

  eval/compare.py [--a factory] [--b bare] [--margin 0.10] [--runs DIR]... [--false-blocks F] <task-dir>...
  eval/compare.py --plan --margin 0.10 [--discordant 0.10] [--pass 0.9]...

Reads each task's scores.tsv (eval/score.sh; in the task's hidden folder, or the task folder for a
task scored before scores moved). An arm's rows are those labelled with the arm (`factory`) or a
trial of it (`factory#1`, `factory#2`...); the latest row per label counts, so a rescore replaces a
trial. A task passes for an arm when a strict majority of its trials passed (2 of 3; 1 of 1); its
pass@1 is the share of its trials that passed. A task counts only when both arms were scored.

Prints the per-task table, then: each arm's majority pass rate with its Wilson 95% interval and its
mean pass@1, the paired difference (a - b) on the majority outcome with Newcombe's interval for
paired proportions and on pass@1 with a paired bootstrap over tasks, the exact McNemar test on the
discordant tasks, median minutes per arm (one decimal), median diff size, and the model each arm
ran. With --margin M (fixed before the run: pre-register it; 0.10 or 10%, never a bare 10) it says
whether a is non-inferior to b: the lower end of Newcombe's interval is above -M.

--plan (with --margin, no tasks) prints how many tasks a tie needs before that lower end can clear
the margin: with --discordant D of the tasks discordant (split evenly) and each arm passing --pass
(default: every concordant task passes, then 90%, 80%, 70%).

--runs DIR (a TP_HOME/runs folder; repeatable) lists, per task and per layer, what the factory's
checks did in each run: a guard refusal, a guard warning (the PR body's), a gate failure, a gate
that could not judge (infra: never a catch), red on base blocking or warning, a retry that turned a
failed attempt into a pass. Per layer it counts how often it fired, how often it blocked the PR, how
many of those a person judged false (--false-blocks: run id<TAB>layer per line), and the minutes of
the runs it falsely blocked. result.tsv does not say why a gate failed: read that run's gate.log
before calling it a catch.
"""
import argparse
import csv
import glob
import math
import os
import random
import statistics
import sys


def hidden_dir(task_dir):
    """Where score.sh keeps a task's scores: its hidden folder (as score.sh finds it)."""
    old = os.path.join(task_dir, "hidden")
    if os.path.isdir(old):
        return old
    root = os.environ.get("EVAL_HIDDEN") or os.path.expanduser("~/.local/share/ticket-to-pr-eval/hidden")
    return os.path.join(root, os.path.basename(os.path.normpath(task_dir)))


def trials(task_dir, arm):
    """The arm's trials on a task: the latest row of each label that is `arm` or `arm#<n>`."""
    path = os.path.join(hidden_dir(task_dir), "scores.tsv")
    if not os.path.exists(path):
        path = os.path.join(task_dir, "scores.tsv")   # a task scored before scores moved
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


# The factory's layers, as --runs and false-blocks.tsv name them.
LAYERS = [
    ("guard", "guard refusal"),
    ("guard-warning", "guard warning"),
    ("gate", "gate failure"),
    ("gate-infra", "gate infra failure (never a catch)"),
    ("redbase-block", "red on base block"),
    ("redbase-warning", "red on base warning"),
    ("retry", "retry, fail to pass"),
]
# body.md warning lines that are not the guard's: red on base, gate notes, risky paths.
NOT_GUARD = ("No test file changed for this", "The changed tests also pass on the base", "Red on base was not judged",
             "Gate note:", "Changes risky paths")


def body_guard_warnings(path):
    """The guard's warnings in a run's PR body: the lines of its > [!WARNING] blocks that are
    '<file>: <what>' and not red on base's, a gate note or the risky-path line."""
    out, inside = [], False
    try:
        lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        return out
    for line in lines:
        if line.strip() == "> [!WARNING]":
            inside = True
        elif not line.startswith(">"):
            inside = False
        elif inside:
            t = line[1:].strip()
            if t and ": " in t and not t.startswith(NOT_GUARD) and not t.startswith(("```", "<")):
                out.append(t)
    return out


def guard_refused_first(run):
    """Whether the guard refused attempt 1: a guard-1.log, or a guard.log naming attempt 1 or
    holding a single refusal (run.sh keeps the guard's reasons there when it refuses)."""
    for name in ("guard-1.log", "guard.log"):
        p = os.path.join(run, name)
        if os.path.exists(p) and os.path.getsize(p) > 0:
            return True
    return False


def run_events(run, r):
    """[(layer, blocked, what)] for one factory run folder and its result.tsv."""
    res, att, red = r.get("result", ""), r.get("attempts", "1"), r.get("red_on_base", "")
    final = {"fail:guard": "guard", "fail:gate": "gate", "fail:infra": "gate-infra"}.get(res)
    ev = []
    if att == "2":   # attempt 1 failed: the guard's if it left a log, else the gate's
        first = "guard" if guard_refused_first(run) else "gate"
        if first != final:
            ev.append((first, False, f"{first} failed attempt 1"))
    if final:
        ev.append((final, True, {"guard": "guard refused the change", "gate": "gate failed",
                                 "gate-infra": "gate could not judge the change"}[final]
                   + (" (both attempts)" if att == "2" and ev == [] else "") + ": no PR"))
    elif att == "2" and res in ("pass", "warn", "block"):
        ev.append(("retry", False, "attempt 2 passed what attempt 1 failed"))
    if res == "block":
        ev.append(("redbase-block", True, f"red on base blocked it ({red})"))
    elif res == "warn":
        ev.append(("redbase-warning", False, f"red on base warned ({red})"))
    gw = body_guard_warnings(os.path.join(run, "body.md"))
    if gw:
        ev.append(("guard-warning", False, f"{len(gw)} guard warning(s): " + " | ".join(gw)[:200]))
    return ev


def num_minutes(r):
    s, m = num(r.get("seconds")), num(r.get("minutes"))
    return s / 60 if s is not None else (m or 0.0)


def catches(run_dirs, tasks, false_blocks=frozenset()):
    """Per task: [(run id, layer, blocked, what)]; and per layer: fired, blocked, judged false,
    minutes of the runs it falsely blocked. From each factory run folder (result.tsv, body.md and
    the guard's log); false_blocks holds (run id, layer) pairs a person judged false."""
    out = {t: [] for t in tasks}
    per = {k: {"fired": 0, "blocked": 0, "false": 0, "lost": 0.0} for k, _ in LAYERS}
    for d in run_dirs:
        for path in sorted(glob.glob(os.path.join(d, "*", "result.tsv"))):
            with open(path) as fh:
                r = dict(line.rstrip("\n").split("\t", 1) for line in fh if "\t" in line)
            if r.get("ticket") not in out:
                continue
            run = os.path.dirname(path)
            rid = os.path.basename(run)
            for layer, blocked, what in run_events(run, r):
                out[r["ticket"]].append((rid, layer, blocked, what))
                p = per[layer]
                p["fired"] += 1
                p["blocked"] += blocked
                if (rid, layer) in false_blocks:
                    p["false"] += 1
                    if blocked:
                        p["lost"] += num_minutes(r)
    return out, per


def read_false_blocks(path):
    """false-blocks.tsv: run id<TAB>layer, one a line (# comments allowed): blocks or warnings a
    person read and judged false."""
    known, pairs = {k for k, _ in LAYERS}, set()
    with open(path) as fh:
        for n, line in enumerate(fh, 1):
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split("\t")
            if len(parts) != 2 or parts[1].strip() not in known:
                sys.exit(f"{path}:{n}: want '<run id><TAB><layer>', layer one of {', '.join(sorted(known))}")
            pairs.add((os.path.basename(parts[0].strip().rstrip("/")), parts[1].strip()))
    return pairs


def margin_arg(v):
    """--margin as a fraction (0.10) or a percentage (10%); a bare number of 1 or more is refused,
    since '10' would read as 1000%."""
    t = v.strip()
    try:
        m = float(t[:-1]) / 100 if t.endswith("%") else float(t)
    except ValueError:
        raise argparse.ArgumentTypeError(f"'{v}' is not a margin: give a fraction (0.10) or a percentage (10%)")
    if not t.endswith("%") and m >= 1:
        raise argparse.ArgumentTypeError(f"'{v}' would be a margin of {m:.0%}: give a fraction (0.10) or a percentage (10%)")
    if not 0 < m < 1:
        raise argparse.ArgumentTypeError(f"'{v}': the margin must be above 0 and below 100%")
    return m


def tie_lower(n, disc, p):
    """Newcombe's lower end when n tasks come out as expected under a tie: a share disc of them
    discordant, split evenly, each arm passing a share p (fractional counts: the expected table)."""
    one = disc * n / 2
    both = (p - disc / 2) * n
    return newcombe_paired(both, one, one, n - both - 2 * one)[0]


def plan(margin, disc, passes):
    """Print, per pass rate, how many tasks a tie needs for Newcombe's lower end to clear -margin."""
    print(f"tasks needed for a tie to show non-inferiority at margin {margin:.0%} "
          f"({disc:.0%} of tasks discordant, split evenly; Newcombe's paired 95% interval)")
    for p in passes:
        if not disc / 2 <= p <= 1 - disc / 2:
            print(f"  each arm passing {p:.0%}: impossible with {disc:.0%} discordant")
            continue
        n = next((n for n in range(2, 20001) if tie_lower(n, disc, p) > -margin), None)
        at = ", ".join(f"n={k}: {tie_lower(k, disc, p):+.1%}" for k in (20, 30))
        print(f"  each arm passing {p:.0%}: n = {n if n else 'over 20000'}   (lower end at {at})")
    print("This is the n at which the expected outcome just clears the margin: a real run scatters "
          "around it, so plan for more.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--a", default="factory", help="first arm's label (default factory)")
    ap.add_argument("--b", default="bare", help="second arm's label (default bare)")
    ap.add_argument("--margin", type=margin_arg, help="non-inferiority margin for a - b: 0.10 or 10%%; fix it before the run")
    ap.add_argument("--runs", action="append", default=[], help="a TP_HOME/runs folder: list each layer's catches")
    ap.add_argument("--false-blocks", help="run id<TAB>layer per line: what a person judged a false block or warning")
    ap.add_argument("--plan", action="store_true", help="with --margin: how many tasks a tie needs to clear it (no tasks)")
    ap.add_argument("--discordant", type=float, default=0.0, help="--plan: expected share of discordant tasks (default 0)")
    ap.add_argument("--pass", dest="passes", type=float, action="append", help="--plan: each arm's expected pass rate (repeatable)")
    ap.add_argument("tasks", nargs="*")
    o = ap.parse_args()
    if o.plan:
        if o.margin is None:
            ap.error("--plan needs --margin")
        if not 0 <= o.discordant < 1:
            ap.error("--discordant is a share: 0 to below 1, e.g. 0.10")
        top = 1 - o.discordant / 2
        plan(o.margin, o.discordant, o.passes or [top] + [p for p in (0.9, 0.8, 0.7) if p < top])
        return 0
    if not o.tasks:
        ap.error("give the task folders (or --plan)")
    false_blocks = read_false_blocks(o.false_blocks) if o.false_blocks else frozenset()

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
        found, per = catches(o.runs, [name for name, _, _ in rows + missing], false_blocks)
        print("catches by layer (factory runs: result.tsv, body.md, the guard's log; read a run's gate.log and diff "
              "before calling it a catch, and list the false ones in --false-blocks)")
        print(f"  {'layer':<36} {'fired':>5} {'blocked':>7} {'judged false':>12} {'catches':>7} {'min lost':>8}")
        for key, name in LAYERS:
            p = per[key]
            caught = 0 if key == "gate-infra" else p["fired"] - p["false"]
            print(f"  {name:<36} {p['fired']:>5} {p['blocked']:>7} {p['false']:>12} {caught:>7} {p['lost']:>8.1f}")
        print("  (catches = fired - judged false; min lost = minutes of the runs a layer falsely blocked)")
        for name in sorted(found):
            for run, layer, blocked, what in found[name]:
                print(f"  {name:<{w}}  {run}  {layer}: {what}{' [judged false]' if (run, layer) in false_blocks else ''}")
        if not any(found.values()):
            print("  no layer fired")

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
