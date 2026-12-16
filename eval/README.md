# eval: the factory against a bare agent, on your own repos' history

Each task is a real commit: the agent gets the code before it and a ticket written from it, and is
scored by the commit's own tests, which it never sees. The same agent runs twice: once through the
factory (`local/run.sh --agent external`: kit, guard, gate, one retry, red on base) and once bare
(a plain clone and the ticket). `compare.py` says whether the gap is real.

```bash
export TP_HOME=~/.cache/ticket-to-pr            # plus TP_UPSTREAM_PROXY / TP_CA_DIR if your network needs them
eval/mine.py ~/src/myrepo --max 40 > cand.jsonl  # commits changing code and tests together, 2-8 files, <=300 lines
# Pick one line, add "id", "type" (feature|bug), "title" and "ticket" (the markdown body), then:
eval/prepare.sh task.json tasks/<id>             # repo/ (base + kit), ticket.md; hidden tests in $EVAL_HIDDEN/<id>
eval/validate.sh tasks/<id>                       # fail-to-pass x3, gold x3, and the stock gate on base
# Factory arm. The agent edits the run's work/ folder (W), builds and tests with
# eval/boxrun.sh W '<cmd>' (the run's own locked network), then touches W/.ticket-done:
local/run.sh --agent external --no-pr tasks/<id>/repo tasks/<id>/repo/backlog/<id>.md
EVAL_MODEL=<model> eval/score.sh tasks/<id> "$(ls -td $TP_HOME/runs/*-<id> | head -1)" factory
# Bare arm, outside tasks/: a clone with the ticket in it (.ticket.md) and no way back to tasks/.
# The agent gets only that folder, and builds and tests with eval/boxrun.sh <folder> '<cmd>':
eval/bare.sh tasks/<id> ~/arms/<id>-bare
EVAL_MODEL=<model> AGENT_SECONDS=<wall time> eval/score.sh tasks/<id> ~/arms/<id>-bare bare
eval/compare.py tasks/*/
```

**Writing the ticket.** Write it as a good issue from the gold diff (`gold.patch` in the hidden
folder): the behaviour wanted, the public names and signatures the hidden tests call (or they
cannot compile), acceptance criteria. No code, no test names. Skip commits whose tests pin
private helpers: no issue could ask for them.

**Hidden tests.** `prepare.sh` writes them to `$EVAL_HIDDEN/<id>/` (default
`~/.local/share/ticket-to-pr-eval/hidden`), outside the task folder, so neither arm's folder sits
next to them; `score.sh` and `validate.sh` read them from there (or from `tasks/<id>/hidden/` for a
task prepared before they moved). Never give an agent a path in `tasks/` or the hidden folder.

**What score.sh does.** It puts every test file back as the base has it, drops test files the arm
added, lays the commit's test files on top, and runs the hidden tests (`test_cmd`, as red on base
does) and the suite of the touched Go packages, or the whole Python suite, in the kit's box. `pass`
needs both. Given a factory run folder, it scores what the factory shipped: the commit when the
run was DONE, else the untouched base. A gate the factory never passed is no PR. The arm's time
comes from the run's `result.tsv` (its `seconds` when recorded, else whole minutes) or from
`AGENT_SECONDS` / `AGENT_MINUTES`, and is written as minutes with one decimal. `EVAL_MODEL` is
written beside each row (and at the top of each score log); `compare.py` says when it is missing
or differs between arms.

**Settings.** `EVAL_PROXY`: the proxy the scoring box (and the bare arm's `boxrun.sh`) fetches
modules through. Default: `TP_UPSTREAM_PROXY` (host:port), else `HTTPS_PROXY`, else none; set it
empty for none. `EVAL_NET` (scoring network, default `host`), `EVAL_TIMEOUT` (seconds per test run,
default 900), `EVAL_HIDDEN` (above), `EVAL_ARM_NET` (the bare arm's network, default `bridge`).

**Two networks, three caches.** `boxrun.sh` on a live factory run's `work/` runs in that run's
locked network (its egress proxy and allowlist; every host lands in the run's `egress/` log) with
the agents' cache, as an in-box agent would. On any other folder (the bare arm) it runs on an open
network with its own cache. Scoring has its own cache too. An in-box agent (`--agent claude`,
`codex`...) needs no `boxrun.sh`: it works in the locked box already.

**validate.sh's gate check** runs `--gate-only` on the untouched base. When it fails, that is the
onboarding cost of the repo: make the edit a person would in `.ticket-to-pr/kit/scripts/check.sh`,
note it in `onboarding.md`, rerun with `EVAL_GATE_ONLY=1`. Both results are kept.

**Limits.** It measures one thing: does the change pass tests a maintainer wrote for the same
issue. Not code quality, not review effort, not tests the agent wrote. The ticket text is written by
a person or an LLM from the answer, so it can leak or omit; read it before you trust a task. Hidden
tests can reject a correct change that chose another error message or name. A handful of tasks
proves nothing: compare.py prints each arm's interval and gives no interval for the difference
until there are enough discordant tasks for one to mean anything. Tasks from public repos may be in
the model's training data; your private repos are the better test.

## What the first run (6 tasks, Dec 16 2026) did and did not measure

Six tasks from samber/lo, more-itertools and humanize; both arms passed 6 of 6, factory median 3.5
minutes against 1.4. Read it as a smoke test of the pipeline, not as evidence about either arm:

- **The network lock and split caches were not exercised.** Both arms' agents worked outside the
  box and built and tested through the same helper: the same container, the host's network and one
  shared cache. Only the factory's gate ran behind the egress proxy. (Now: `boxrun.sh` puts a
  factory arm's builds in the run's locked network, and the bare arm on its own cache.)
- **The bare arm was kept from the answers by instructions alone.** Its ticket sat in the task
  folder next to `hidden/`, and only the worker's brief said not to look there. (Now: `bare.sh`
  puts the ticket in the clone and removes the way back to the task folder, and the hidden tests
  live outside it.)
- **Which model each worker ran was not recorded**, so the arms may not have run the same model.
  (Now: `EVAL_MODEL` on every score row.)
- **The tickets restate the fix** (the exact behaviour, names and error text the hidden tests
  check), and the repos are public, so the model may have seen the commits: easy, possibly
  contaminated tasks, on which a bare agent is expected to do well.
- **Two tasks (lo-b94f70fa, lo-cdc90ff8) fail on base only because the hidden tests call functions
  that do not exist yet** (`build_fail`): they check that the new names exist and behave, not a
  change to existing behaviour.
- **Every stock gate failed on its untouched base** (old lint debt, a toolchain newer than the
  repo's, an audit that could not reach the network), so each task needed a hand edit to its gate.
  The kit's gates now judge only what a change adds and keep audits advisory; on these three repos
  the stock gates pass on the base without edits.
