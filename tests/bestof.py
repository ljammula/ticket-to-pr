#!/usr/bin/env python3
"""Offline tests of best of N's pick and spend (local/lib/bestof.py): python3 tests/bestof.py"""
import importlib.util
import os
import subprocess
import tempfile

spec = importlib.util.spec_from_file_location("bestof", os.path.join(os.path.dirname(__file__), "..", "local", "lib", "bestof.py"))
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)

fails = 0


def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f"\n  want {want!r} got {got!r}"))


def c(k, ok=True, result="pass", patch=None, warnings=0, lines=10, red="red", review=(), need=True):
    return {"k": k, "ok": ok, "result": result, "patch": patch or f"p{k}", "warnings": warnings, "lines": lines, "red": red,
            "review": review, "red_needed": need}


# --- the order: DONE, red on base, votes, guard warnings, size, number --------------------------------
check("none passed: 0", b.pick([c(1, ok=False), c(2, ok=False)]), 0)
check("only a passing attempt can win, however small the rest", b.pick([c(1, ok=False, lines=1), c(2, lines=99)]), 2)
check("red on base passed beats a warning, even with more votes",
      b.pick([c(1, red="green", patch="a"), c(2, red="green", patch="a"), c(3, lines=50)]), 3)
check("red beats red on base not judged, which beats a warning",
      b.pick([c(1, red="green", lines=1), c(2, red="unknown (a build error)", lines=2), c(3, lines=50)]), 3)
check("not judged beats a warning", b.pick([c(1, red="green", lines=1), c(2, red="unknown", lines=50)]), 2)
# the rank is what red on base recorded, whatever result the runner gave (it records warn for these)
check("red (no runner for ...) beats green, though larger",
      b.pick([c(1, result="warn", red="red (no runner for: tests/a.sh)", lines=40), c(2, red="green", lines=3)]), 1)
check("not judged (unknown) beats green", b.pick([c(1, result="warn", red="unknown", lines=40), c(2, red="green", lines=3)]), 1)
check("a bug's red (new API) beats green", b.pick([c(1, result="warn", red="red (new API)", lines=40), c(2, red="green", lines=3)]), 1)
check("green last only where a failing test is asked for: a chore's green is not penalised",
      b.pick([c(1, red="green", lines=3, need=False), c(2, red="none", lines=40, need=False)]), 1)
check("red (no runner for ...) is not unknown", b.pick([c(1, red="unknown", lines=3), c(2, red="red (no runner for: x)", lines=40)]), 2)
check("more attempts with the same change beat a smaller change",
      b.pick([c(1, lines=1, patch="a"), c(2, lines=40, patch="b"), c(3, lines=40, patch="b")]), 2)
check("votes count passing attempts only",
      b.pick([c(1, lines=40, patch="b"), c(2, ok=False, patch="b"), c(3, lines=1, patch="a")]), 3)
# --- the cross-model review (issue 131): after votes, before guard warnings; no effect when none ran ---
check("fewer blocking findings beat fewer guard warnings",
      b.pick([c(1, warnings=0, review=(1, 1, 1)), c(2, warnings=3, review=(0, 1, 4))]), 2)
check("then fewer findings of high severity", b.pick([c(1, review=(0, 2, 2)), c(2, lines=50, review=(0, 1, 5))]), 2)
check("then fewer findings", b.pick([c(1, review=(0, 0, 3)), c(2, lines=50, review=(0, 0, 1))]), 2)
check("an unreviewed attempt (review error) after a reviewed one", b.pick([c(1, review=None), c(2, lines=50, review=(0, 1, 9))]), 2)
check("votes still beat the review", b.pick([c(1, patch="a", review=(0, 0, 4)), c(2, patch="a", review=(0, 0, 4)),
                                             c(3, review=(0, 0, 0))]), 1)
check("red on base still beats the review", b.pick([c(1, red="green", review=(0, 0, 0)), c(2, review=(1, 1, 1))]), 2)
check("no review ran: the pick is as before", b.pick([c(1, warnings=2, lines=1), c(2, warnings=0, lines=30)]), 2)
check("review(): no row is (), error is None", (b.review({}), b.review({"review": "error"})), ((), None))
check("review(): the counts after fix rounds",
      b.review({"review": "findings", "review_blocking": "0", "review_high": "1", "review_findings": "3"}), (0, 1, 3))
check("review(): a count that is not a number reads as unreviewed",
      b.review({"review": "pass", "review_blocking": "x", "review_high": "0", "review_findings": "0"}), None)
check("fewer guard warnings beat a smaller change", b.pick([c(1, warnings=2, lines=1), c(2, warnings=0, lines=30)]), 2)
check("smaller change next", b.pick([c(1, lines=30), c(2, lines=5)]), 2)
check("a tie goes to the lower number", b.pick([c(2, lines=5), c(1, lines=5)]), 1)
check("an unreadable patch id gets no votes", b.votes([dict(c(1), patch=None), dict(c(2), patch=None)]), {1: 0, 2: 0})

# --- a run folder: attempts with real commits, status files, cost.tsv; the pick and the merged spend --
d = tempfile.mkdtemp()


def git(*a, cwd):
    subprocess.run(["git", *a], cwd=cwd, check=True, capture_output=True,
                   env=dict(os.environ, GIT_CONFIG_GLOBAL=os.path.join(d, "gc"), GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@e",
                            GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@e"))


def attempt(k, status, result, body, warnings="", cost="", rev=""):
    a = os.path.join(d, f"attempt-{k}")
    w = os.path.join(a, "work")
    os.makedirs(w)
    git("init", "-q", f"--separate-git-dir={a}/git", w, cwd=d)
    open(os.path.join(w, "a.py"), "w").write("x = 0\n")
    git("add", "-A", cwd=w)
    git("commit", "-qm", "base", cwd=w)
    open(os.path.join(w, "a.py"), "w").write(body)
    git("commit", "-qam", "change", cwd=w)
    open(os.path.join(d, f"attempt-{k}.status"), "w").write(f"{status}\n")
    open(os.path.join(a, "result.tsv"), "w").write(f"ticket\tT-1\nresult\t{result}\n{rev}")
    open(os.path.join(a, "guard-warnings"), "w").write(warnings)
    open(os.path.join(a, "cost.tsv"), "w").write("step\tinput\toutput\tcache_read\tcache_write\tusd\treported\n" + cost)


plan = "saved:plan\t100\t10\t0\t0\t0.10\tyes\n"
attempt(1, 0, "pass", "x = 1\ny = 2\n", cost=plan + "agent-1\t10\t5\t0\t0\t0.01\tyes\ntotal\t110\t15\t0\t0\t0.11\t2 of 2\n",
        rev="review\tfindings\nreview_findings\t2\nreview_high\t1\nreview_blocking\t0\n")
attempt(2, 0, "pass", "x = 1\n", "lockfile: changed\n", plan + "agent-1\t20\t5\t0\t0\t0.02\tyes\n")
attempt(3, 0, "pass", "x  =  1\n", cost=plan + "agent-1\t30\t5\t0\t0\t0.03\tyes\nagent-2\t1\t1\t0\t0\t-\tno\n")
attempt(4, 1, "fail:gate", "x = 9\n", cost=plan + "agent-1\t40\t5\t0\t0\t0.04\tyes\n")
cands = [b.attempt(d, k) for k in range(1, 5)]
check("attempt: lines added plus removed", [x["lines"] for x in cands], [3, 2, 2, None])
check("attempt: whitespace alone is the same change (patch-id)", cands[1]["patch"] == cands[2]["patch"], True)
check("attempt: guard warnings counted", [x["warnings"] for x in cands], [0, 1, 0, 0])
check("attempt: the review's counts from result.tsv, () where none ran", [x["review"] for x in cands], [(0, 1, 2), (), (), ()])
check("attempt: a failed run is out", [x["ok"] for x in cands], [True, True, True, False])
check("attempt: its own tokens, not the plan's", [x["tokens"] for x in cands], [15, 25, 37, 45])
for word, want in (("red_needed\tno\n", False), ("red_needed\tyes\n", True), ("", True)):   # as ticket_result writes it; none: an older run's
    e = tempfile.mkdtemp(dir=d)
    os.makedirs(os.path.join(e, "attempt-1"))
    open(os.path.join(e, "attempt-1", "result.tsv"), "w").write(f"result\tpass\n{word}")
    check(f"attempt: red_needed read from result.tsv ({word.strip() or 'no row'})", b.attempt(e, 1)["red_needed"], want)
check("pick: 2 and 3 agree; 3 has no guard warning", b.pick(cands), 3)
rows = b.merged_sessions(d, 4)
check("spend: the plan once, then each attempt's sessions marked",
      [r["step"] for r in rows], ["saved:plan", "a1:agent-1", "a2:agent-1", "a3:agent-1", "a3:agent-2", "a4:agent-1"])
check("main prints the pick", subprocess.run(["python3", os.path.join(os.path.dirname(spec.origin), "bestof.py"), d, "4"],
                                             capture_output=True, text=True).stdout, "3\n")
tsv = open(os.path.join(d, "bestof.tsv")).read().splitlines()
check("bestof.tsv: a row per attempt, one picked", (len(tsv), sum(r.split("\t")[9] == "yes" for r in tsv)), (5, 1))
check("bestof.tsv: the review column, last", [r.split("\t")[10] for r in tsv], ["review", "0/1/2", "-", "-", "-"])
check("bestof.tsv: a failed attempt's row", tsv[4].split("\t")[:7], ["4", "1", "fail:gate", "-", "0", "0", "-"])
check("cost.sessions: header and six rows", len(open(os.path.join(d, "cost.sessions")).read().splitlines()), 7)

print(f"\n{fails} failed")
raise SystemExit(1 if fails else 0)
