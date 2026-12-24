# Margin and verdict rule
Written 2026-12-24, before any arm ran on this set. Nothing here changes after the first scored run.

**Question.** On the same model, is the factory's work as good as the bare agent's?

**Runs.** Factory (`local/run.sh`, planning skipped, reviewer, reproduce first, memory and best of N off) against bare
(`eval/bare.sh`). Same model, same ticket, one trial an arm on every task. Current model: Claude Opus 5.6 (training data
to Oct 2026), so every task started after its cutoff.

**Outcome.** A task is a pass when `eval/score.sh` says `pass`: the commit's hidden tests and the whole suite. A factory run
that does not end DONE shipped nothing and is a fail. `suspect` is a fail until a person has read the diff. `error`
(infrastructure) is scored again; if the arm itself was cut off by infrastructure, it runs again once. No other rerun.

**Margin.** 10 points, `compare.py --margin 0.10`. The verdict reads the 95% interval of factory minus bare:

| Interval | Verdict |
|---|---|
| lower end above 0 | the factory is better |
| lower end above -10 points | the factory is as good as bare, within the margin |
| upper end below 0 | the factory is worse |
| anything else | not shown, and reported in those words |

The interval that decides is `compare.py`'s paired Newcombe one. Its paired bootstrap interval is printed beside it, but
when no task differs the bootstrap is a single point (0 to 0), which would claim certainty that 35 tasks cannot give.

**What 35 tasks can show** (paired Newcombe, worked out before the run):

| Result on 35 tasks | Interval | Verdict |
|---|---|---|
| both arms pass all 35 | -9.9 to +9.9 | as good, just |
| both pass 30, both fail 5 | -7.1 to +7.1 | as good |
| both pass 34, only bare passes 1 | -14.5 to +7.3 | not shown |
| each arm alone passes 1, both pass 33 | -12.0 to +12.0 | not shown |
| both pass 33, only the factory passes 2 | -5.0 to +18.6 | as good |
| both pass 30, only the factory passes 5 | +1.5 to +29.4 | better |

So 35 is the smallest set that can settle a perfect tie. One task lost by the factory alone, with none won back, leaves
the answer open. If the arms differ on 5% of tasks a tie needs 44 tasks, on 10% it needs 55 (`compare.py --plan
--discordant 0.05`).

**Stopping.** No look at the verdict before all tasks are scored, and no added tasks or trials to move it. The result is
published whichever way it falls.

**Pilot.** Five tasks, both arms, to measure tokens and find faults in the harness. They are the first valid tasks in
the selection order: 2 Go, 2 Python, 1 Node. Their rows count in the full run only if the kit, the brief and the model are
unchanged; otherwise those tasks run again. A pilot arm that passes 0.5M tokens is a reason to stop and trim before
the full run. Five tasks say nothing about which arm is better.

**Tokens** are the total each agent's harness reports when it ends (`--agent external` runs leave `cost.tsv` empty), the
same count the earlier runs in `eval/hard/README.md` used, so the numbers can be compared. It has no split into input,
output and cache.
