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
eval/validate.sh tasks/<id>                       # fail-to-pass x3, gold x3 (and its test counts), the stock gate on base
# Factory arm. The agent edits the run's work/ folder (W), builds and tests with
# eval/boxrun.sh W '<cmd>' (the run's own locked network), then touches W/.ticket-done:
local/run.sh --agent external --no-pr tasks/<id>/repo tasks/<id>/repo/backlog/<id>.md
EVAL_MODEL=<model> eval/score.sh tasks/<id> "$(ls -td $TP_HOME/runs/*-<id> | head -1)" factory#1
# Bare arm, outside tasks/: a clone with the ticket in it (.ticket.md) and no way back to tasks/.
# The agent gets only that folder, and builds and tests with ./.ticket-run '<cmd>' (a box):
eval/bare.sh tasks/<id> ~/arms/<id>-bare-1
EVAL_MODEL=<model> AGENT_SECONDS=<wall time> eval/score.sh tasks/<id> ~/arms/<id>-bare-1 bare#1
# ...trials #2 and #3 the same way, then (margin fixed before the run):
eval/compare.py --margin 0.10 --runs $TP_HOME/runs tasks/*/
```

**Writing the ticket.** Write it as a good issue from the gold diff (`gold.patch` in the hidden
folder): the behaviour wanted, the public names and signatures the hidden tests call (or they
cannot compile), acceptance criteria. No code, no test names. Skip commits whose tests pin
private helpers: no issue could ask for them.

**Hidden tests.** `prepare.sh` writes them to `$EVAL_HIDDEN/<id>/` (default
`~/.local/share/ticket-to-pr-eval/hidden`), outside the task folder, so neither arm's folder sits
next to them; `score.sh` and `validate.sh` read them from there (or from `tasks/<id>/hidden/` for a
task prepared before they moved). The task as given (its clone, gold commit, base, subject and file
list) goes there too, as `task.json`; `tasks/<id>/task.json` keeps only id, type, title and ticket.
(`validate.sh` moves them for a task prepared before; `score.sh` warns.) Keep the task.json you
wrote outside `tasks/` as well. Never give an agent a path in `tasks/` or the hidden folder.

**Separation is by convention.** Both arms' agents run as your OS user, so either could read the
hidden folder if it went looking: nothing but its brief stops it. The builds and tests are boxed
(`boxrun.sh`, `.ticket-run`: a container that mounts the arm's folder alone), the agents are not,
unless you run them in a box or as another user.

**What score.sh does.** It puts every test file back as the base has it, drops test files the arm
added, and lays the commit's test files on top. Every runner file the arm changed, added or removed
goes back to the commit's version when the commit changed it too, else to the base's (or away):
`conftest.py` anywhere, `pytest.ini`, `tox.ini`, `setup.cfg`, `setup.py`, `pyproject.toml`,
`uv.lock`, `sitecustomize.py`, `.pth` files, a `pytest` module or folder, `package.json` and its
lock, jest/vitest/mocha config, `go.mod`/`go.sum`/`go.work`, `vendor/` (a conftest hook can turn
every failure into a pass; a `pytest11` entry point can drop tests). Whole files go back, so a
dependency the arm added to `pyproject.toml` goes too, unless the commit added it. Then it runs the
hidden tests (`test_cmd`, as red on base does) and the suite of the Go packages the arm or the
commit touched, or the whole Python suite, in the kit's box, with a JUnit report (pytest) or
`go test -json`, and counts the tests that ran (not skipped) per run and suite. The first scoring
of a task (or `validate.sh`) scores the gold commit and keeps its counts in the hidden folder
(`counts.tsv`); a run in which fewer tests ran is `short`, which fails. `pass` needs both runs to
pass. The arm's code (not its tests) naming pytest's hooks or internals makes a passing row
`suspect`: code inside the package can flip results, which no reset undoes; it counts as a fail
until you read the diff. The log's header lists the files reset. Counting covers pytest and Go;
a `npm test` run is not counted. Given a factory run folder, it scores what the factory shipped:
the commit when the run was DONE, else the untouched base. A gate the factory never passed is no
PR. The arm's time comes from the run's `result.tsv` (its `seconds` when recorded, else whole
minutes) or from `AGENT_SECONDS` / `AGENT_MINUTES`, and is written as minutes with one decimal.
`EVAL_MODEL` is written beside each row (and at the top of each score log); `compare.py` says when
it is missing or differs between arms.

**Trials.** An agent run is noisy, so run each arm more than once per task and label the scores
`factory#1`, `factory#2`, `factory#3` (and `bare#1`...). `compare.py` takes the latest row per
label; a task passes for an arm on a strict majority of its trials (2 of 3), and each arm's mean
pass@1 (the share of trials that passed, averaged over tasks) is printed beside it. A plain
`factory` label is one trial.

**Non-inferiority.** `compare.py` prints the difference in pass rate (factory − bare) on the
majority outcome with Newcombe's 95% interval for paired proportions (method 10), and the
difference in mean pass@1 with a paired bootstrap over tasks (10,000 resamples, fixed seed). Decide
the margin before the run, e.g. "the factory may lose at most 10 points", and pass it as
`--margin 0.10`: the factory is non-inferior when Newcombe's lower end is above −10%. At n = 6 with
both arms at 6 of 6 that lower end is −39%: no small run shows non-inferiority at a useful margin.

**Gate catches.** `--runs $TP_HOME/runs` lists, per task, the factory runs whose `result.tsv`
shows the factory's checks at work: a gate that failed once and passed on the retry (`attempts`
2), a gate that failed twice, a guard refusal, red on base blocking or warning. `result.tsv` does
not say why a gate failed: read the run's `gate.log` before you call one a catch, and point
`--runs` at a folder holding only the eval's runs.

**Settings.** `EVAL_PROXY`: the proxy the scoring box (and the bare arm's `boxrun.sh`) fetches
modules through. Default: `TP_UPSTREAM_PROXY` (host:port), else `HTTPS_PROXY`, else none; set it
empty for none. `EVAL_NET` (scoring network, default `host`), `EVAL_TIMEOUT` (seconds per test run,
default 900), `EVAL_HIDDEN` (above), `EVAL_ARM_NET` (the bare arm's network, default `bridge`).
Internal, set by `validate.sh`: `EVAL_COUNTS_OUT` (write the tree's test counts there),
`EVAL_COUNTS_AUTO=0` (do not score the gold commit when its counts are missing).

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
proves nothing: read the width of the difference's interval before its middle. Tasks from public
repos may be in the model's training data; your private repos are the better test.

## What the first run (6 tasks, Dec 16 2026) did and did not measure

Six tasks from samber/lo, more-itertools and humanize; the score files say both arms passed 6 of
6, factory median 3.5 minutes against 1.4. That is not what the factory first did. Its first run
of lo-795f6b97 was NOT DONE: the gate failed on an infrastructure step (the advisory govulncheck
could not reach the module proxy through the egress lookup) after 13 minutes. Two lo runs
(lo-b94f70fa, lo-cdc90ff8) stopped on a run-name clash (three runs started in the same second and
their boxes took the same container name; `result.tsv` records it as `fail:guard`) and were rerun.
By this README's own rule (a gate the factory never passed is no PR), the first run was 5 of 6 for
the factory; the score rows are reruns. One trial per arm, no margin, no test counts: read it as a
smoke test of the pipeline, not as evidence about either arm:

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
