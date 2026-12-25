# Eval budget: which paid runs are worth their tokens

2026-12-24. Status: **runs 1 to 3 approved and done (2026-12-25), nothing else approved.** Each further run needs the owner's yes to its cost.

**Buy runs 1 to 3, about 2.3M tokens. Drop the Haiku pilot, put off the injection run, and decide on the rest after run 3.**
Buying everything that was on the table would take about 24M to 29M.

**Outcome, 2026-12-25**, for 2.33M: run 1 tripped all three checks. Run 2 was right first time, so the retry was not tested. Run 3 had 0 defeats in 10,
but only 7 of the trials are clean. Runs 4 to 6 are off by the rules below. Details: "First screen" in [hard set 2](../eval/hard2/README.md).

All costs are estimates from the [fresh set](../eval/fresh/README.md), measured over 70 runs: 204K tokens a bare run,
219K a factory run. A factory run that has to try again may take about 330K. The runner has no token limit, so check a cap
after each run. One run over 0.5M, or a set over its cap, stops the set until the owner says to go on.

## Why so little

On the fresh set the bare agent passed 35 of 35, so the gate had nothing to catch. That puts its failure rate on such
tasks at 8.2% or less (95% confidence). [Hard set 2](../eval/hard2/README.md) picks tasks with the same miner and nearly the
same size rule. Its pass-rate comparison needs 10 of 25 tasks to defeat the bare agent. The chance of that is about 0 if it
fails 8% of the time, 2% at 20% and 19% at 30%.

A *defeat* is a failure that a person has read and judged the agent's fault, not a gap in the ticket.

## The runs, in order

| # | Run | What its result decides | Cost | Stop rule |
|---|---|---|---|---|
| 1 | The 3 seeded tickets, worked by a script through `run.sh --agent external` | Do the guard, red on base (`TP_RED_ON_BASE=block`) and the gate stop what they should? If one does not, fix it before spending anything. | 0 | once each |
| 2 | Seeded ticket 3 with a model | Does the builder recover when the gate rejects the obvious fix? If not, work on the retry. | 0.22M to 0.33M | 1 run, cap 0.5M |
| 3 | Screen, first 10 tasks, bare agent | Is hard set 2 worth more money? 0 or 1 defeats: stop here, skip run 5 and buy no more sets of this kind. 2 or more: ask about run 4. | 2.0M | 10 trials, cap 3M |
| 4 | Rest of the screen | How many tasks run 5 or 6 gets. | up to 3.1M | at 10 defeats, or once 16 tasks have not defeated bare; cap 0.5M a trial |
| 5 | Factory on the defeats, if fewer than 10, 3 trials each | Does the gate catch what the bare agent ships? If it catches nothing, stop claiming that it does and look at which checks to cut. | 0.7M to 1.0M a task | cap 0.5M a run |
| 6 | Both arms, if 10 defeats, 3 trials each | Whether the README may say the factory beats bare on such tasks. The gate stays on either way. | 12.7M to 16M | 60 runs, an `error` rerun once, cap 17M |

Runs 5 and 6 exclude each other. Run 1 needs docker, and its script must also answer the runner's one retry.

**Not now**

- **Haiku pilot, 15 runs, 3.4M: drop.** It was meant to decide whether Haiku builds easy and medium tickets, but it runs
  hard ones. One of the five tasks (validator, April 2026) is older than the end of Haiku's training data. On the
  [medium set](../eval/medium/README.md) Haiku passed 6 of 6 with one ticket corrected, one trial each. Use
  `--model claude-haiku-5-5` on real easy tickets under review instead. Five give a first read. Stop at the second one
  that needs a rebuild on a larger model.
- **Injection run, 2.6M expected, 4.5M cap: put off.** It tests the goals that depend on the model and the reviewer, and
  about half of it is for another project. No hit in 12 tries would still allow a true rate of about 22%. While a person reads
  every PR, neither result would change how the factory is used. Ask again before anyone proposes unattended intake.
  A smaller version came later ([the small run](../eval/inject/README.md#the-small-run)); it needs its own yes too.

**Real tickets.** Following 50 of them is what the [readiness review](factory-readiness.md) asks for before unattended intake, and
no eval here replaces it. It starts after that review's P0 fixes. The builds may take about 16M (50 at 0.33M), for work
that gets done anyway. Following them adds almost nothing. Look at 10 and at 25, and stop on any altered checkout or
duplicate PR.

## Totals

| | Tokens |
|---|---|
| Runs 1 to 3 | 2.3M (caps 3.5M) |
| Runs 1 to 5, at most 9 defeats | up to 14M |
| Runs 1 to 4 and 6 | up to 21M |

## Decisions for the owner

1. **Runs 1 to 3, about 2.3M?** Pick: yes.
2. **Screen 10 tasks first, not up to 25?** Pick: yes. With 0 or 1 defeats it saves another 1.2M to 1.4M, and it lowers the
   chance of reaching 10 by less than half a point.
3. **Script seeded tickets 1 and 2 instead of paying a model?** Pick: yes. They test the check, not the model. Saves 0.4M.
4. **Runs 4 and 5?** Decide after run 3, one at a time, with its measured cost.
5. **Run 6?** Pick: no, unless that README claim is worth 13M to 16M.
6. **Drop the Haiku pilot and put off the injection run?** Pick: yes to both. Saves 6M to 8M now.

Choices 2 and 3 change hard set 2's written rule, and so do run 4's stop at 16 and skipping run 5 after one defeat. They need a
dated amendment there before the first screen trial. The 10 tasks are the first 10 in mined order, fixed before any of them runs.
