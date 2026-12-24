#!/usr/bin/env python3
"""Best of N (TP_BEST_OF, local/run.sh): pick the attempt that ships, and merge the attempts' spend.

  python3 bestof.py <best-of run folder> <n>

Each attempt is <folder>/attempt-<k>/, a whole run of local/run.sh --no-pr (its result.tsv,
cost.tsv, guard-warnings and git/), with <folder>/attempt-<k>.status, that run's exit status. Writes
<folder>/bestof.tsv (a row per attempt, the pick marked) and <folder>/cost.sessions (every attempt's
agent sessions, each step marked a<k>:, a reviewed plan's saved: rows once), and prints the number
of the attempt to ship, or 0 when none passed.

The pick uses what the runner itself checked first, never a hidden test. In order:
  1. it ran to DONE: exit 0, so the gate passed, red on base did not block it, and it committed
  2. red on base: the change's tests failed on the base (red), before red on base not judged
     (unknown, n/a, none), before the tests passing on the base (green)
  3. votes: more attempts made the same change (git patch-id --stable: whitespace and line numbers
     ignored), as Agentless votes on normalized patches
  4. the cross-model review, only when it ran (TP_REVIEW_AGENT; off by default, and then this step
     ties): fewer blocking findings (high severity, high confidence), then fewer of high severity,
     then fewer findings; an attempt it did not review (it did not finish) after every reviewed one.
     A model's opinion, so it comes after the runner's own checks and only breaks their ties.
  5. fewer guard warnings (what the guard let through for a reviewer to read)
  6. the smaller change (lines added plus removed)
  7. the lower attempt number
"""
import csv
import os
import subprocess
import sys

COLS = ("input", "output", "cache_read", "cache_write", "usd")
HEAD = ("step",) + COLS + ("reported",)


def read_result(path):
    """result.tsv as a dict ({} when it is missing)."""
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return dict(line.rstrip("\n").split("\t", 1) for line in fh if "\t" in line)
    except OSError:
        return {}


def read_sessions(path):
    """cost.tsv's session rows (no header, no total), as dicts; [] when it is missing."""
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            rows = list(csv.DictReader(fh, delimiter="\t"))
    except OSError:
        return []
    return [r for r in rows if r.get("step") not in (None, "", "step", "total")]


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def git(gitdir, *args, data=None):
    """git on the attempt's own git directory, never through its work folder (no hooks, no drivers)."""
    p = subprocess.run(["git", "--git-dir", gitdir, "-c", "core.hooksPath=/dev/null", *args],
                       input=data, capture_output=True, check=False)
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def change(gitdir):
    """(patch id, lines added plus removed) of the attempt's commit; (None, None) when unreadable."""
    diff = ["diff", "-a", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", "HEAD~1", "HEAD"]
    patch = git(gitdir, *diff)
    stat = git(gitdir, *diff, "--numstat")
    if patch is None or stat is None:
        return None, None
    pid = git(gitdir, "patch-id", "--stable", data=patch.encode())
    lines = 0
    for row in stat.splitlines():
        f = row.split("\t")
        lines += sum(int(x) if x.isdigit() else 1 for x in f[:2])   # a binary file ("-") counts 1
    return (pid.split()[0] if pid else None), lines


def attempt(folder, k):
    """What the pick needs of attempt k."""
    a = os.path.join(folder, f"attempt-{k}")
    try:
        with open(os.path.join(folder, f"attempt-{k}.status"), encoding="utf-8") as fh:
            status = fh.read().strip()
    except OSError:
        status = "?"
    r = read_result(os.path.join(a, "result.tsv"))
    try:
        with open(os.path.join(a, "guard-warnings"), encoding="utf-8", errors="replace") as fh:
            warnings = sum(1 for line in fh if line.strip())
    except OSError:
        warnings = 0
    c = {"k": k, "status": status, "result": r.get("result", "-"), "red": r.get("red_on_base", "-"),
         "red_needed": r.get("red_needed") != "no",
         "warnings": warnings, "patch": None, "lines": None, "review": review(r)}
    c["ok"] = status == "0" and c["result"] in ("pass", "warn")
    if c["ok"]:
        c["patch"], c["lines"] = change(os.path.join(a, "git"))
        c["ok"] = c["lines"] is not None   # DONE with no readable commit cannot ship
    own = [s for s in read_sessions(os.path.join(a, "cost.tsv")) if not s["step"].startswith("saved:")]
    tok = [num(s.get(x)) for s in own for x in COLS[:4] if num(s.get(x)) is not None]
    c["tokens"] = sum(tok) if tok else None   # None: no session reported (an external agent's)
    usd = [num(s.get("usd")) for s in own if num(s.get("usd")) is not None]
    c["usd"] = sum(usd) if usd else None
    return c


def review(r):
    """(blocking, high, findings) the review left on the attempt, after its fix rounds; None when it
    ran and did not finish; () when no review ran (TP_REVIEW_AGENT unset or off for the size)."""
    v = r.get("review")
    if not v:
        return ()
    if v == "error":
        return None
    n = [r.get(x, "") for x in ("review_blocking", "review_high", "review_findings")]
    return tuple(int(x) for x in n) if all(x.isdigit() for x in n) else None


def review_rank(c):
    """Lower is better: findings as counted, an unreviewed attempt after every reviewed one."""
    rv = c.get("review", ())
    return (1,) if rv is None else (0,) + rv


def votes(cands):
    """{k: how many passing attempts made the same change}."""
    ids = [c["patch"] for c in cands if c["ok"] and c["patch"]]
    return {c["k"]: (ids.count(c["patch"]) if c["ok"] and c["patch"] else 0) for c in cands}


def red_rank(c):
    """What red on base recorded: 0 the change's tests failed on the base (red...); 2 they passed
    there (green), when the ticket's type asks for a failing test (the runner records red_needed); 1 not judged (unknown, n/a, none, or no record). The run's result is not read:
    since unknown and partial evidence give warn, it no longer tells them apart."""
    red = c.get("red", "")
    return 0 if red.startswith("red") else 2 if red == "green" and c.get("red_needed", True) else 1


def key(c, v):
    """The sort key of a passing attempt: lower is better (the module's docstring has the order)."""
    return (red_rank(c), -v[c["k"]], review_rank(c), c["warnings"], c["lines"], c["k"])


def pick(cands):
    """The number of the attempt to ship, or 0 when none passed."""
    v = votes(cands)
    ok = sorted((c for c in cands if c["ok"]), key=lambda c: key(c, v))
    return ok[0]["k"] if ok else 0


def merged_sessions(folder, n):
    """Every attempt's sessions, step marked a<k>:; a reviewed plan's (saved:) once, from the first
    attempt that has them, since each attempt starts from the same plan."""
    out, saved = [], False
    for k in range(1, n + 1):
        rows = read_sessions(os.path.join(folder, f"attempt-{k}", "cost.tsv"))
        plan = [r for r in rows if r["step"].startswith("saved:")]
        if plan and not saved:
            out += plan
            saved = True
        out += [dict(r, step=f"a{k}:{r['step']}") for r in rows if not r["step"].startswith("saved:")]
    return out


def review_cell(c):
    """bestof.tsv's review column: blocking/high/findings, "error" when it did not finish, "-" when none ran."""
    rv = c.get("review", ())
    return "error" if rv is None else ("/".join(map(str, rv)) if rv else "-")


def fmt(v, usd=False):
    if v is None:
        return "-"
    return f"{v:.6f}" if usd else f"{v:.0f}"


def main(argv):
    if len(argv) != 3 or not argv[2].isdigit():
        print(__doc__.splitlines()[2].strip(), file=sys.stderr)
        return 2
    folder, n = argv[1], int(argv[2])
    cands = [attempt(folder, k) for k in range(1, n + 1)]
    win, v = pick(cands), votes(cands)
    with open(os.path.join(folder, "bestof.tsv"), "w", encoding="utf-8") as fh:
        fh.write("attempt\texit\tresult\tred_on_base\tvotes\tguard_warnings\tlines\ttokens\tusd\tpicked\treview\n")
        for c in cands:
            fh.write("\t".join(map(str, (c["k"], c["status"], c["result"], c["red"], v[c["k"]], c["warnings"],
                                         "-" if c["lines"] is None else c["lines"], fmt(c["tokens"]),
                                         fmt(c["usd"], True), "yes" if c["k"] == win else "no", review_cell(c)))) + "\n")
    with open(os.path.join(folder, "cost.sessions"), "w", encoding="utf-8") as fh:
        fh.write("\t".join(HEAD) + "\n")
        for r in merged_sessions(folder, n):
            fh.write("\t".join(r.get(h) or "-" for h in HEAD) + "\n")
    print(win)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
