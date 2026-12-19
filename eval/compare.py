#!/usr/bin/env python3
"""Pair the factory and the bare agent on the same tasks and say how sure we can be of the gap.

  eval/compare.py [--a factory] [--b bare] [--margin 0.10] [--runs DIR]... [--false-blocks F] <task-dir>...
  eval/compare.py --plan --margin 0.10 [--discordant 0.10] [--pass 0.9]...
  eval/compare.py --touches FILE      (human minutes per merged PR alone: real tickets)

Reads each task's scores.tsv (eval/score.sh; in the task's hidden folder, or the task folder for a
task scored before scores moved). An arm's rows are those labelled with the arm (`factory`) or a
trial of it (`factory#1`, `factory#2`...); the latest row per label counts, so a rescore replaces a
trial. A task passes for an arm when a strict majority of its trials passed (2 of 3; 1 of 1); its
pass@1 is the share of its trials that passed. A task counts only when both arms were scored.

Prints the per-task table, then: each arm's majority pass rate with its Wilson 95% interval and its
mean pass@1, the paired difference (a - b) on the majority outcome with Newcombe's interval for
paired proportions and on pass@1 with a paired bootstrap over tasks, the exact McNemar test on the
discordant tasks, median minutes per arm (one decimal), median diff size, and the model each arm
ran. It also says, per arm, how many trials passed the hidden tests and how many the full suite (a
pass needs both), and how many of those passed only after score.sh's rerun (flaky, quarantined), and
each arm's model spend where its agent reported it (score.sh's usd and tok_* columns: dollars in total
and per ticket, tokens per ticket; per task in the table; "not recorded" where no trial has it), and each
arm's human minutes per merged PR from eval/touch.sh's log (--touches; tracked, not a pass bar): the
mean (every touch, on attempts that never merged too, over the merged PRs) and the median of each
merged PR's own touches. With --margin M (fixed before the run: pre-register it; 0.10 or 10%, never a bare 10) it says
whether a is non-inferior to b: the lower end of Newcombe's interval is above -M.

--plan (with --margin, no tasks) prints how many tasks a tie needs before that lower end can clear
the margin: with --discordant D of the tasks discordant (split evenly) and each arm passing --pass
(default: every concordant task passes, then 90%, 80%, 70%).

--runs DIR (a TP_HOME/runs folder; repeatable) lists, per task and per layer, what the factory's
checks did in each run: a guard refusal, a guard warning (the PR body's), a gate failure, a gate
that could not judge (infra: never a catch), red on base blocking or warning, a retry that turned a
failed attempt into a pass. Only the run a factory score row names counts (score.sh records it);
other runs of the task (reruns, aborted runs) are listed, not counted. With no task folders it
reads every run (real tickets). Every fire is "fired, not confirmed" until a person reads the run:
--confirmed-catches (run id<TAB>layer<TAB>note) says it stopped a real fault, --false-blocks (run
id<TAB>layer) says it was wrong. A catch is a confirmed fire; on an eval task it counts only where
the bare agent plus CI shipped a defect (eval/barecheck.sh: a bare trial whose tree the gate passes
and the hidden tests fail). Per layer it prints fires, blocks, what is unconfirmed, false, the
minutes the false ones cost, confirmed, catches, and the exact 95% upper bound of the catch rate
per run (Clopper-Pearson; 1 - 0.05^(1/n) when it caught nothing). It then splits the factory's
spend by step over those same runs, from each run's cost.tsv (local/lib/spend.sh): plan (plan,
plan-revise, a reviewed plan's saved: sessions), build (agent-1), retry (agent-2 on): mean tokens in,
out, cache read and cache write per run that had the step, each step's share of all tokens, and
mean dollars where the CLI reported them. A best of N run (TP_BEST_OF, local/lib/bestof.sh) counts
every attempt's sessions (a<k>:agent-1 is a build), and a line after the table gives its attempts.
"""
import argparse
import csv
import glob
import math
import os
import random
import re
import statistics
import sys


def hidden_dir(task_dir):
    """Where score.sh keeps a task's scores: its hidden folder (as score.sh finds it)."""
    old = os.path.join(task_dir, "hidden")
    if os.path.isdir(old):
        return old
    root = os.environ.get("EVAL_HIDDEN") or os.path.expanduser("~/.local/share/ticket-to-pr-eval/hidden")
    return os.path.join(root, os.path.basename(os.path.normpath(task_dir)))


def score_rows(task_dir, arm):
    """The latest row of each label that is `arm` or `arm#<n>`, by label."""
    path = os.path.join(hidden_dir(task_dir), "scores.tsv")
    if not os.path.exists(path):
        path = os.path.join(task_dir, "scores.tsv")   # a task scored before scores moved
    if not os.path.exists(path):
        return {}
    by_label = {}
    with open(path) as fh:
        for r in csv.DictReader(fh, delimiter="\t"):
            if r["label"] == arm or r["label"].startswith(arm + "#"):
                by_label[r["label"]] = r
    return by_label


def trials(task_dir, arm):
    """The arm's trials on a task: the latest row of each label, unless it is an infrastructure error
    (score.sh's status error: a network or setup failure, twice), which is no outcome: errors() lists it."""
    by_label = score_rows(task_dir, arm)
    return [by_label[k] for k in sorted(by_label) if by_label[k]["status"] != "error"]


def errors(task_dir, arm):
    """The labels whose latest row is an infrastructure error: not scored, to rescore."""
    by_label = score_rows(task_dir, arm)
    return [k for k in sorted(by_label) if by_label[k]["status"] == "error"]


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


# A trial's model spend, as score.sh records it where the agent reported it (local/lib/spend.sh).
SPEND = (("usd", "dollars"), ("tok_in", "in"), ("tok_out", "out"), ("tok_cache_read", "cache read"),
         ("tok_cache_write", "cache write"))


def spend(r):
    """{column: value} for the spend columns this row recorded ('-', empty or absent: not recorded)."""
    out = {}
    for k, _ in SPEND:
        v = num(r.get(k))
        if v is not None and v >= 0 and math.isfinite(v):
            out[k] = v
    return out


def tokens(x):
    return f"{x / 1e6:.1f}M" if x >= 1e6 else f"{x / 1e3:.1f}k" if x >= 1e3 else f"{x:.0f}"


def spend_summary(rs):
    """An arm's spend over its trials: dollars in total and per ticket (a trial is one ticket's run),
    tokens per ticket, each over the trials that recorded it; "not recorded" when none did."""
    rs = list(rs)
    got = [spend(r) for r in rs]
    usd = [s["usd"] for s in got if "usd" in s]
    parts = []
    if usd:
        parts.append(f"${sum(usd):.4f} total, ${statistics.mean(usd):.4f} per ticket ({len(usd)} of {len(rs)} trials)")
    toks = []
    for k, name in SPEND[1:]:
        xs = [s[k] for s in got if k in s]
        if xs:
            toks.append(f"{tokens(statistics.mean(xs))} {name}")
    if toks:
        k = sum(1 for s in got if any(c in s for c, _ in SPEND[1:]))
        parts.append(f"tokens per ticket {', '.join(toks)} ({k} of {len(rs)} trials)")
    if not parts:
        return "not recorded"
    if not usd:
        parts.insert(0, "dollars not recorded")
    return "; ".join(parts)


def spend_cell(rs):
    """A task's spend for one arm: mean dollars per trial, else mean tokens, else '-'."""
    got = [spend(r) for r in rs]
    usd = [s["usd"] for s in got if "usd" in s]
    if usd:
        return f"${statistics.mean(usd):.2f}"
    tok = [sum(v for k, v in s.items() if k != "usd") for s in got if s]
    return f"{tokens(statistics.mean(tok))} tok" if tok else "-"


# Human touches on a ticket (eval/touch.sh): tracked, not a pass bar.
TOUCH_TYPES = ("ticket", "plan", "steer", "review", "fix")


def touches_path(o):
    """eval/touch.sh's log: --touches, else $EVAL_TOUCHES, else $TP_HOME/touches.tsv."""
    home = os.environ.get("TP_HOME") or os.path.expanduser("~/.cache/ticket-to-pr")
    return o.touches or os.environ.get("EVAL_TOUCHES") or os.path.join(home, "touches.tsv")


PR_URL = re.compile(r"^https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/([1-9][0-9]*)(?:[/?#].*)?$")
PR_ID = re.compile(r"^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#([1-9][0-9]*)$")


def pr_id(task):
    """touch.sh's pr_id: a PR's URL or <owner/repo>#<n> as owner/repo#n in lower case, else as it is."""
    m = PR_URL.match(task) or PR_ID.match(task)
    return f"{m.group(1).lower()}#{m.group(2)}" if m else task


def read_touches(path, tasks=None):
    """{arm: {"min": {type: minutes}, "own": {attempt: minutes}, "merged": {attempt: bool},
    "attempts": set}} from eval/touch.sh's log (time, arm, task, type, minutes, note[, source]). An
    attempt is (label, task): a trial label (factory#2) counts for its arm, as its own attempt, so each
    merged trial is a merged PR and a later trial's "merged no" does not undo an earlier one. The
    latest merged row of an attempt wins. A ticket or plan touch logged on the bare arm label (factory,
    no trial) with no merged row of its own is the task's, shared by its trials: when the arm has
    other attempts on that task, its minutes are spread evenly over the task's merged attempts (still
    in the mean when none merged) and it is no attempt of its own. tasks: only these tasks (None: every
    task, for real tickets)."""
    out = {}
    if not os.path.exists(path):
        return out
    shared = {}   # (arm, task): ticket and plan minutes on the bare arm label
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            p = line.rstrip("\n").split("\t")
            if len(p) < 5 or p[:2] == ["time", "arm"]:
                continue
            arm, task, kind = p[1].split("#", 1)[0], pr_id(p[2]), p[3]
            if tasks is not None and task not in tasks:
                continue
            a = out.setdefault(arm, {"min": {}, "own": {}, "merged": {}, "attempts": set()})
            at = (p[1], task)
            if kind == "merged":
                w = (p[5] if len(p) > 5 else "").split()[:1]
                if w and w[0] in ("yes", "no"):
                    a["merged"][at] = w[0] == "yes"
                    a["attempts"].add(at)
            elif kind in TOUCH_TYPES:
                m = num(p[4])
                if m is not None and m > 0 and math.isfinite(m):
                    a["min"][kind] = a["min"].get(kind, 0.0) + m
                    if kind in ("ticket", "plan") and "#" not in p[1]:
                        shared[(arm, task)] = shared.get((arm, task), 0.0) + m
                    else:
                        a["own"][at] = a["own"].get(at, 0.0) + m
                        a["attempts"].add(at)
    for (arm, task), m in shared.items():
        a, at = out[arm], (arm, task)
        others = [x for x in a["attempts"] if x[1] == task and x != at]
        if at in a["merged"] or not others:   # the bare label is the attempt (factory t1 ... merged yes)
            a["own"][at] = a["own"].get(at, 0.0) + m
            a["attempts"].add(at)
            continue
        won = [x for x in others if a["merged"].get(x)]
        for x in won:
            a["own"][x] = a["own"].get(x, 0.0) + m / len(won)
    return out


def mins(x):
    return f"{x:.1f}".rstrip("0").rstrip(".")


def human_summary(a):
    """An arm's human minutes: by type, merged PRs, and per merged PR two ways: the mean (every
    touch, on attempts that never merged too, over the merged PRs) and the median of each merged
    PR's own touches; "not recorded" when the log has none."""
    if not a or not a["min"]:
        return "not recorded"
    total = sum(a["min"].values())
    by = ", ".join(f"{k} {mins(a['min'][k])}" for k in TOUCH_TYPES if k in a["min"])
    merged = [at for at, yes in a["merged"].items() if yes]
    unknown = len(a["attempts"] - set(a["merged"]))
    tickets = len({t for _, t in a["attempts"]})
    out = f"{mins(total)} min ({by}) on {tickets} ticket(s), {len(a['attempts'])} attempt(s); {len(merged)} merged PR(s)"
    if merged:
        own = statistics.median(a["own"].get(at, 0.0) for at in merged)
        out += (f"; mean {total / len(merged):.1f} min per merged PR (all touches, failed attempts included)"
                f"; median {own:.1f} (each merged PR's own touches)")
    else:
        out += "; no merged PR: minutes per merged PR not defined"
    return out + (f"; merged not recorded on {unknown} attempt(s)" if unknown else "")


def print_human(o, tasks=None):
    """The "human min" lines: each arm's minutes per merged PR, from eval/touch.sh's log."""
    got = read_touches(touches_path(o), tasks)
    for arm in [o.a, o.b] + sorted(k for k in got if k not in (o.a, o.b)):
        print(f"human min {arm:<9} {human_summary(got.get(arm))}")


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
             "Red on base was off",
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


def guard_refused_first(run, r):
    """Whether the guard refused attempt 1: result.tsv's first_attempt when run.sh recorded it, else
    a guard-1.log, or a guard.log (older runs kept the guard's reasons there)."""
    if r.get("first_attempt"):
        return r["first_attempt"] == "guard"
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
    if att == "2":   # attempt 1 failed: the guard's if it refused, else the gate's
        first = "guard" if guard_refused_first(run, r) else "gate"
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


def retry_minutes(run):
    """What a second attempt cost: from the end of attempt 1's agent to the end of attempt 2's
    (the agent logs' times), when both are kept; else 0."""
    try:
        return max(0.0, (os.path.getmtime(os.path.join(run, "agent-2.log"))
                         - os.path.getmtime(os.path.join(run, "agent-1.log"))) / 60)
    except OSError:
        return 0.0


def upper95(k, n):
    """One-sided 95% upper bound of a rate seen k times in n (exact, Clopper-Pearson): for k = 0
    it is 1 - 0.05^(1/n), about 3/n. A layer that caught nothing may still catch up to this often."""
    if n == 0:
        return 1.0
    if k >= n:
        return 1.0
    lo, hi = k / n, 1.0
    for _ in range(60):   # P(X <= k; n, p) falls as p rises: find where it is 0.05
        mid = (lo + hi) / 2
        cdf = sum(math.comb(n, i) * mid ** i * (1 - mid) ** (n - i) for i in range(k + 1))
        lo, hi = (mid, hi) if cdf > 0.05 else (lo, mid)
    return hi


def read_runs(run_dirs):
    """Every factory run under the folders: (run id, folder, result.tsv as a dict)."""
    out = []
    for d in run_dirs:
        for path in sorted(glob.glob(os.path.join(d, "*", "result.tsv"))):
            with open(path) as fh:
                r = dict(line.rstrip("\n").split("\t", 1) for line in fh if "\t" in line)
            out.append((os.path.basename(os.path.dirname(path)), os.path.dirname(path), r))
    return out


def catches(run_dirs, tasks, scored=None, judged=None, missed=None):
    """What the factory's layers did, per ticket, and per layer.

    tasks: the tickets to read (None: every run, for real tickets). scored: ticket -> the run ids its
    factory score rows name; a ticket with any counts only those runs (a rerun or an aborted run is
    listed, not counted). judged: (run id, layer) -> "confirmed" or "false" (a person read the run).
    missed: ticket -> True when the bare agent plus CI shipped a defect on it, False when not, absent
    when its bare arms were not checked (eval/barecheck.sh). A catch is a confirmed fire, and on an
    eval task only where missed is True: what the factory stopped that a bare agent plus CI let by.

    Returns (per ticket [(run id, layer, blocked, what, verdict)], per layer counts, runs counted,
    [(ticket, run id)] not counted)."""
    scored, judged, missed = scored or {}, judged or {}, missed if missed is not None else {}
    out, skipped, n = {}, [], 0
    per = {k: {"fired": 0, "blocked": 0, "unconfirmed": 0, "false": 0, "lost": 0.0, "confirmed": 0,
               "catches": 0} for k, _ in LAYERS}
    for rid, run, r in read_runs(run_dirs):
        t = r.get("ticket", "")
        if tasks is not None and t not in tasks:
            continue
        if scored.get(t) and rid not in scored[t]:
            skipped.append((t, rid))
            continue
        n += 1
        for layer, blocked, what in run_events(run, r):
            v = judged.get((rid, layer), "")
            p = per[layer]
            p["fired"] += 1
            p["blocked"] += blocked
            if layer == "gate-infra":
                verdict = "never a catch"
            elif v == "false":
                p["false"] += 1
                p["lost"] += num_minutes(r) if blocked else retry_minutes(run)
                verdict = "judged false"
            elif v == "confirmed":
                p["confirmed"] += 1
                if tasks is None or missed.get(t) is True:
                    p["catches"] += 1
                    verdict = "CATCH"
                elif missed.get(t) is False:
                    verdict = "confirmed, but the bare agent plus CI shipped no defect on this task: not counted"
                else:
                    verdict = "confirmed, but the bare arms are not checked (eval/barecheck.sh): not counted"
            else:
                p["unconfirmed"] += 1
                verdict = "fired, not confirmed"
            out.setdefault(t, []).append((rid, layer, blocked, what, verdict))
    return out, per, n, skipped


def read_judged(confirmed_path, false_path):
    """confirmed-catches.tsv (run id<TAB>layer<TAB>note: a person read the run and the layer stopped
    a real fault) and false-blocks.tsv (run id<TAB>layer: judged false), # comments allowed:
    (run id, layer) -> "confirmed" | "false". A pair in both is refused."""
    known, out = {k for k, _ in LAYERS}, {}
    for path, verdict, cols in ((confirmed_path, "confirmed", (3,)), (false_path, "false", (2, 3))):
        if not path:
            continue
        with open(path) as fh:
            for n, line in enumerate(fh, 1):
                line = line.split("#", 1)[0].rstrip()
                if not line.strip():
                    continue
                parts = [x.strip() for x in line.split("\t")]
                if len(parts) not in cols or parts[1] not in known or (verdict == "confirmed" and not parts[2]):
                    want = "<run id><TAB><layer><TAB><note>" if verdict == "confirmed" else "<run id><TAB><layer>"
                    sys.exit(f"{path}:{n}: want '{want}', layer one of {', '.join(sorted(known))}")
                key = (os.path.basename(parts[0].rstrip("/")), parts[1])
                if out.get(key, verdict) != verdict:
                    sys.exit(f"{path}:{n}: {key[0]} {key[1]} is both confirmed and judged false")
                out[key] = verdict
    return out


def bare_checks(task_dir, rows):
    """The bare arm's trees under the factory's checks (barecheck.tsv in the hidden folder, the latest
    row per label), each joined to its score row: [(label, status, gate, guard, why)]."""
    path = os.path.join(hidden_dir(task_dir), "barecheck.tsv")
    if not os.path.exists(path):
        return []
    by = {}
    with open(path) as fh:
        for r in csv.DictReader(fh, delimiter="\t"):
            by[r["label"]] = r
    status = {r["label"]: r["status"] for r in rows}
    return [(k, status.get(k, "unscored"), by[k]["gate"], by[k]["guard"], by[k].get("why") or "-")
            for k in sorted(by) if k in status]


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
    ap.add_argument("--confirmed-catches", help="run id<TAB>layer<TAB>note per line: fires a person confirmed stopped a real fault")
    ap.add_argument("--plan", action="store_true", help="with --margin: how many tasks a tie needs to clear it (no tasks)")
    ap.add_argument("--discordant", type=float, default=0.0, help="--plan: expected share of discordant tasks (default 0)")
    ap.add_argument("--pass", dest="passes", type=float, action="append", help="--plan: each arm's expected pass rate (repeatable)")
    ap.add_argument("--touches", help="eval/touch.sh's log (default $EVAL_TOUCHES, else $TP_HOME/touches.tsv); alone: print its human minutes")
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
    if not o.tasks and not o.runs and not o.touches:
        ap.error("give the task folders, --runs (real tickets), --touches, or --plan")
    judged = read_judged(o.confirmed_catches, o.false_blocks)

    rows, missing = [], []
    for t in o.tasks:
        name = os.path.basename(os.path.normpath(t))
        a, b = trials(t, o.a), trials(t, o.b)
        (rows if a and b else missing).append((name, Arm(a) if a else None, Arm(b) if b else None, t))
    rc = compare(o, rows, missing) if o.tasks else 0
    if not o.tasks:   # real tickets: every task in the log
        print_human(o)
    if o.runs:
        print()
        report_catches(o, rows + missing, judged)
        print()
        report_steps(o, rows + missing)
    return rc


def compare(o, rows, missing):
    """The per-task table and the paired comparison; 1 when no task has both arms scored."""
    w = max([len(r[0]) for r in rows + missing] + [4])
    c = max(len(o.a), len(o.b), 10)
    print(f"{'task':<{w}}  {o.a:>{c}}  {o.b:>{c}}  {'min a':>6} {'min b':>6}  {'lines a':>7} {'lines b':>7}  "
          f"{'spend a':>9} {'spend b':>9}")
    for name, a, b, _ in rows:
        print(f"{name:<{w}}  {a.cell():>{c}}  {b.cell():>{c}}  {a.median('minutes'):>6} {b.median('minutes'):>6}  "
              f"{a.median('lines'):>7} {b.median('lines'):>7}  {spend_cell(a.rows):>9} {spend_cell(b.rows):>9}")
    for name, a, b, t in missing:
        err = errors(t, o.a) + errors(t, o.b)
        why = f"error (infrastructure): {', '.join(err)}, rescore" if err else "an arm is not scored"
        print(f"{name:<{w}}  {a.cell() if a else '-':>{c}}  {b.cell() if b else '-':>{c}}  not paired: {why}")
    # Rows lost to the infrastructure (a module download that could not reach the proxy) are not
    # fails: they are told apart, and the task counts only on the arms' other rows.
    errs = sorted((x[0], k) for x in rows + missing for k in errors(x[3], o.a) + errors(x[3], o.b))

    n = len(rows)
    print()
    if n == 0:
        print("No task has both arms scored: nothing to compare.")
        return 1
    pairs = [(a.majority, b.majority) for _, a, b, _ in rows]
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
    # What a pass is made of: the hidden tests (the commit's own) and the whole suite (nothing else
    # broke), per trial; flaky and quarantined runs passed only after score.sh's rerun.
    for col, what in (("hidden", "hidden tests pass"), ("full", "full suite passes")):
        parts = []
        for arm, i in ((o.a, 1), (o.b, 2)):
            r = [row for x in rows for row in x[i].rows]
            ok = [x.get(col) for x in r if x.get(col) in ("pass", "flaky", "quarantined")]
            extra = ", ".join(f"{ok.count(k)} {k}" for k in ("flaky", "quarantined") if ok.count(k))
            parts.append(f"{arm} {len(ok)}/{len(r)} trials{f' ({extra}: passed on rerun)' if extra else ''}")
        print(f"{what:<19} {';  '.join(parts)}")
    # Model spend, tracked (not a limit): where each arm's agent reported it (score.sh's usd, tok_*).
    for arm, i in ((o.a, 1), (o.b, 2)):
        print(f"spend {arm:<13} {spend_summary(row for x in rows for row in x[i].rows)}")
    # Human minutes per merged PR, tracked (not a pass bar): eval/touch.sh's log, these tasks only.
    print_human(o, {x[0] for x in rows + missing})
    nl, nh = newcombe_paired(both, only_a, only_b, neither)
    print(f"difference          {(pa - pb) / n:+.0%}   95% [{nl:+.0%}, {nh:+.0%}]  "
          f"({o.a} - {o.b}, majority outcome; Newcombe, paired)")
    diffs = [round(a.pass1 - b.pass1, 9) for _, a, b, _ in rows]   # 2/3 - 1/3 - 1/3 is 0, not -0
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
    if any(r["status"] == "suspect" for x in rows for arm in x[1:3] for r in arm.rows):
        notes.append("a row is suspect (the arm's code reaches into pytest): it counts as a fail until a person reads its diff")
    if errs:
        notes.append(f"{len(errs)} row(s) are errors (infrastructure), counted neither as a pass nor as a fail: "
                     + ", ".join(f"{t} {k}" for t, k in errs) + "; rescore them")
    if notes:
        print()
        for s in notes:
            print(f"NOTE: {s}.")
    return 0


# Where an arm's tokens go, from each factory run's cost.tsv (local/lib/spend.sh): one row per agent
# session. A reviewed plan's sessions are marked saved: and count as plan.
STEPS = ("plan", "repro", "build", "retry", "review", "fix", "other")
STEP_COLS = ("input", "output", "cache_read", "cache_write", "usd")


def step_of(name):
    """plan and plan-revise: plan; agent-1: build; agent-2 and later: retry; review: review (the
    cross-model review, local/lib/review.sh); review-fix-N: fix (its fix rounds); repro: repro (the
    answer key written before the build, local/lib/repro.sh); else other."""
    name = name.split(":")[-1]
    m = re.fullmatch(r"agent-(\d+)", name)
    if name.startswith("plan"):
        return "plan"
    if m:
        return "build" if m.group(1) == "1" else "retry"
    if name == "review":
        return "review"
    if name.startswith("review-fix-"):
        return "fix"
    if name == "repro":
        return "repro"
    return "other"


def run_steps(run):
    """{step: {column: sum}} over the run's cost.tsv session rows ({} when it has none)."""
    out = {}
    try:
        with open(os.path.join(run, "cost.tsv")) as fh:
            rows = list(csv.DictReader(fh, delimiter="\t"))
    except OSError:
        return out
    for r in rows:
        if r.get("step") in (None, "", "step", "total"):
            continue
        got = {k: v for k in STEP_COLS if (v := num(r.get(k))) is not None and v >= 0 and math.isfinite(v)}
        if got:
            s = out.setdefault(step_of(r["step"]), {})
            for k, v in got.items():
                s[k] = s.get(k, 0.0) + v
    return out


def step_spend(run_dirs, tasks=None, scored=None):
    """(runs with a cost.tsv, {step: [the step's sums in each run that had it]}) over the runs
    catches() counts: the ticket's, and only the run its factory score row names when it names one."""
    scored, n, per = scored or {}, 0, {k: [] for k in STEPS}
    for rid, run, r in read_runs(run_dirs):
        t = r.get("ticket", "")
        if (tasks is not None and t not in tasks) or (scored.get(t) and rid not in scored[t]):
            continue
        st = run_steps(run)
        n += bool(st)
        for k, v in st.items():
            per[k].append(v)
    return n, per


def best_of_runs(run_dirs, tasks=None, scored=None):
    """[(attempts, passed, tokens per attempt)] of the counted runs that were best of N."""
    scored, out = scored or {}, []
    for rid, run, r in read_runs(run_dirs):
        t = r.get("ticket", "")
        if (tasks is not None and t not in tasks) or (scored.get(t) and rid not in scored[t]):
            continue
        n = num(r.get("best_of"))
        if not n or n < 2:
            continue
        per = {}
        try:
            with open(os.path.join(run, "cost.tsv")) as fh:
                for row in csv.DictReader(fh, delimiter="\t"):
                    m = re.match(r"a(\d+):", row.get("step") or "")
                    if m:
                        per[m.group(1)] = per.get(m.group(1), 0.0) + sum(num(row.get(c)) or 0.0 for c in STEP_COLS[:4])
        except OSError:
            pass
        out.append((int(n), int(num(r.get("best_of_passed")) or 0), statistics.mean(per.values()) if per else None))
    return out


def report_steps(o, tasks):
    """The factory's spend split by step: mean tokens per run that had the step, and each step's
    share of all tokens. Tracked, not a limit."""
    names = [t[0] for t in tasks] if o.tasks else None
    scored = {name: {r.get("run") for r in (a.rows if a else []) if r.get("run")} for name, a, _, _ in tasks}
    n, per = step_spend(o.runs, names, scored)
    if n == 0:
        print("spend by step: no counted run has a cost.tsv")
        return
    tok = {k: [sum(v.get(c, 0.0) for c in STEP_COLS[:4]) for v in per[k]] for k in STEPS}
    total = sum(sum(x) for x in tok.values()) or 1.0
    print(f"spend by step ({n} factory run(s) with a cost.tsv; per run that had the step)")
    print(f"  {'step':<6} {'runs':>4} {'in':>7} {'out':>7} {'c.read':>7} {'c.write':>7} {'tokens':>7} {'share':>6} {'dollars':>8}")
    for k in STEPS:
        if not per[k]:
            continue
        m = [tokens(statistics.mean(v.get(c, 0.0) for v in per[k])) for c in STEP_COLS[:4]]
        usd = [v["usd"] for v in per[k] if "usd" in v]
        d = f"${statistics.mean(usd):.4f}" if usd else "-"
        print(f"  {k:<6} {len(per[k]):>4} {m[0]:>7} {m[1]:>7} {m[2]:>7} {m[3]:>7} "
              f"{tokens(statistics.mean(tok[k])):>7} {sum(tok[k]) / total:>6.0%} {d:>8}")
    bo = best_of_runs(o.runs, names, scored)
    if bo:
        each = [t for _, _, t in bo if t is not None]
        print(f"  best of N: {len(bo)} run(s), {statistics.mean(a for a, _, _ in bo):.1f} attempts and "
              f"{statistics.mean(p for _, p, _ in bo):.1f} passed per run"
              + (f", {tokens(statistics.mean(each))} tokens per attempt" if each else ""))


def report_catches(o, tasks, judged):
    """What each layer did in the factory's runs, what it cost, and what it caught: a confirmed fire
    that, on an eval task, the bare agent plus CI let by (see eval/README.md)."""
    names = [t[0] for t in tasks] if o.tasks else None
    scored, missed, checks = {}, {}, []
    for name, a, b, tdir in tasks:
        scored[name] = {r.get("run") for r in (a.rows if a else []) if r.get("run")}
        bc = bare_checks(tdir, b.rows if b else [])
        if bc:   # a trial whose tree CI passes and the hidden tests fail: a defect it would ship
            missed[name] = any(g == "pass" and st != "pass" for _, st, g, _, _ in bc)
            checks += [(name,) + x for x in bc]
    found, per, n, skipped = catches(o.runs, names, scored, judged, missed)
    print(f"layers in the factory's runs ({n} run(s) counted{': the run each factory score row names' if any(scored.values()) else ''})")
    print(f"  {'layer':<36} {'fired':>5} {'blocked':>7} {'unconfirmed':>11} {'false':>5} {'min lost':>8} "
          f"{'confirmed':>9} {'catches':>7}  catch rate, 95% upper")
    for key, name in LAYERS:
        p = per[key]
        rate = "never a catch" if key == "gate-infra" else f"{p['catches']}/{n}, <= {upper95(p['catches'], n):.0%}"
        print(f"  {name:<36} {p['fired']:>5} {p['blocked']:>7} {p['unconfirmed']:>11} {p['false']:>5} {p['lost']:>8.1f} "
              f"{p['confirmed']:>9} {p['catches']:>7}  {rate}")
    print("  (unconfirmed: fired, no one has read it; false: judged false (--false-blocks); min lost: the runs it falsely\n"
          "   blocked, or the second attempt a false refusal cost; confirmed: --confirmed-catches; catches: confirmed, and on\n"
          "   an eval task, a defect the bare agent plus CI shipped there. A layer that caught nothing may still catch up to\n"
          "   its upper bound: retire it only if it costs time and that bound is below what you decided it must catch.)")
    for name in sorted(found):
        for rid, layer, blocked, what, verdict in found[name]:
            print(f"  {name}  {rid}  {layer}: {what}  [{verdict}]")
    for name, rid in skipped:
        print(f"  {name}  {rid}  not counted: no factory score row names this run (a rerun or an aborted run?)")
    if not any(found.values()):
        print("  no layer fired")
    unnamed = sorted(name for name, a, _, _ in tasks if a and not scored[name])
    if unnamed:
        print(f"  NOTE: the factory scores of {', '.join(unnamed)} name no run (scored before score.sh recorded it): "
              "every run of those tasks is counted, reruns and aborted runs too.")
    if names is not None:
        print()
        if not checks:
            print("bare arms under the factory's checks: none checked (eval/barecheck.sh): no catch can be counted on an eval task")
        else:
            print("bare arms under the factory's checks (eval/barecheck.sh: the guard, and the gate as CI)")
            for name, label, st, gate, guard, why in checks:
                print(f"  {name}  {label}  hidden {st}, gate {gate}, guard {guard}  {why}")
            for layer, hit in (("guard", lambda x: x[4] == "refused"), ("gate", lambda x: x[3] == "fail")):
                fired = [x for x in checks if hit(x)]
                bad = [x for x in fired if x[2] != "pass"]
                beyond = [x for x in bad if x[3] == "pass"]
                print(f"  {layer}: would stop {len(fired)} of {len(checks)} bare tree(s): {len(bad)} that fail the hidden tests"
                      + (f" ({len(beyond)} of them CI passes)" if layer == "guard" else "")
                      + f", {len(fired) - len(bad)} that pass them (style, or a false alarm: read the log)")
            shipped = sorted(t for t, m in missed.items() if m)
            print(f"  bare agent plus CI shipped a defect (gate passed, hidden tests failed) on {len(shipped)} of "
                  f"{len(missed)} checked task(s){': ' + ', '.join(shipped) if shipped else ''}")


if __name__ == "__main__":
    sys.exit(main())
