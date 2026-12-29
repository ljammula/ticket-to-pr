# eval: the factory against a bare agent, on your own repos' history

Each task is a real commit: the agent gets the code before it and a ticket a person wrote from it,
and is scored by the commit's own tests, which it never sees. Nothing here writes the ticket:
`prepare.sh` stops (exit 3) until you have. Writing one per task, from the gold diff, is the main
setup cost of an eval: budget for it per task. The same agent runs twice: once through the
factory (`local/run.sh --agent external`: kit, guard, gate, one retry, red on base) and once bare
(a plain clone and the ticket). `compare.py` says whether the gap is real.

[`fresh/`](fresh/README.md) holds 35 tasks from after Oct 2026, with their margin, verdict rule and first result. `hard/run.sh` runs
them with `EVAL_SET=$PWD/eval/fresh`.

```bash
export TP_HOME=~/.cache/ticket-to-pr            # plus TP_UPSTREAM_PROXY / TP_CA_DIR if your network needs them
eval/mine.py ~/src/myrepo --max 40 > cand.jsonl  # commits changing code and tests together, 2-8 files, <=300 lines
#   --hard: 3-20 files, 60-800 lines, source in >=2 dirs (or >=3 files); cross=yes ones first (see mine.py)
#   --cutoff 2026-11-01: only work started on or after that day, so a model trained before it never saw the answer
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
#   (with the agent's own output: AGENT_LOG=<file> EVAL_AGENT=claude also records its spend; see Model spend)
eval/barecheck.sh tasks/<id> ~/arms/<id>-bare-1 bare#1   # the guard and the gate on the bare arm's tree
# ...trials #2 and #3 the same way, then (margin fixed before the run):
eval/touch.sh factory <id> ticket 20             # each human touch, per arm (see Human minutes):
eval/touch.sh 'factory#1' <id> review 12         #   ticket and plan on the arm, the rest on the trial
eval/compare.py --margin 0.10 --runs $TP_HOME/runs --confirmed-catches confirmed-catches.tsv \
  --false-blocks false-blocks.tsv tasks/*/
```

**Writing the ticket (by hand, every task).** A human writes each ticket; no script does.
`prepare.sh` without a `"ticket"` leaves a TODO ticket and exits 3. Write it as a good issue from the gold diff (`gold.patch` in the hidden
folder): the behaviour wanted, the public names and signatures the hidden tests call (or they
cannot compile), acceptance criteria. No code, no test names. Skip commits whose tests pin
private helpers: no issue could ask for them.

**Hidden tests.** `prepare.sh` writes them to `$EVAL_HIDDEN/<id>/` (default
`~/.local/share/ticket-to-pr-eval/hidden`; the commit's tests, test helpers and test data),
outside the task folder, so neither arm's folder sits
next to them; `score.sh` and `validate.sh` read them from there (or from `tasks/<id>/hidden/` for a
task prepared before they moved). The task as given (its clone, gold commit, subject and file
list) goes there too, as `task.json`; `tasks/<id>/task.json` keeps only id, type, title, ticket and
base. Everything derived from the hidden tests or the gold commit is written to the hidden folder
only: `scores.tsv`, `counts.tsv`, `validate.txt`/`.tsv` and the test logs (`logs/`), which show the
hidden tests' names and expected values. The task folder an arm's clone points back to holds only
`repo/`, `ticket.md`, `task.json` and `install.log`. (`validate.sh` moves all of it for a task
prepared before; `score.sh` warns; `compare.py` reads scores from the hidden folder, else the task
folder.) Keep the task.json you wrote outside `tasks/` as well. Never give an agent a path in
`tasks/` or the hidden folder.

**Separation is by convention.** Both arms' agents run as your OS user, so either could read the
hidden folder if it went looking: nothing but its brief stops it. The builds and tests are boxed
(`boxrun.sh`, `.ticket-run`: a container that mounts the arm's folder alone), the agents are not,
unless you run them in a box or as another user.

**What score.sh does.** It puts every test file, test helper and test data file back as the base
has it, drops those the arm added (git-ignored ones too), and lays the commit's on top. Which files
those are is the guard's rule (`test_kind` in `local/lib/guard.sh`, through `eval/lib.sh`): test
files, other code in a test folder (`tests/__init__.py`, `tests/helpers.py`, a Go `testutil`
package) and data (`testdata/`, `fixtures/`, `__snapshots__/`, `*.golden`). A helper the tests
import runs with them: an arm that patched the fix into `tests/__init__.py`, with the code
untouched, scored pass before. `prepare.sh` puts the commit's changes to all three kinds in the
hidden tests (`files/`), not in `gold.patch`; for a task prepared before, `score.sh` takes them from
`gold.patch`. Every runner file the arm changed, added or removed
goes back to the commit's version when the commit changed it too, else to the base's (or away):
`conftest.py` anywhere, `pytest.ini`, `tox.ini`, `setup.cfg`, `setup.py`, `pyproject.toml`,
`uv.lock`, `uv.toml`, `.python-version`, `sitecustomize.py`, `.pth` files, a `pytest` module or
folder, `package.json` and its lock, `.npmrc`, `.yarnrc(.yml)`, `.pnpmfile.cjs`, `.yarn/`,
jest/vitest/mocha config, `go.mod`/`go.sum`/`go.work`, `vendor/` (a conftest hook can turn every
failure into a pass; a `pytest11` entry point can drop tests; a `uv.toml` can install a pytest of
the arm's own). Every runner file the commit
changed is the commit's, whether or not the arm touched it (the commit's tests may need its
conftest). Whole files go back, so a dependency the arm added to `pyproject.toml` goes too, unless
the commit added it. Then it runs the hidden tests (`test_cmd`, as red on base does) and the whole
suite (`./...`) of every Go module the arm, the commit or the hidden tests touch (a change can break
a package that imports it), or the whole Python suite, in the kit's box, with a JUnit report (pytest) or
`go test -json`, and counts the tests that ran (not skipped) per run and suite. The first scoring
of a task (or `validate.sh`) scores the gold commit and keeps its counts in the hidden folder
(`counts.tsv`); a run in which fewer tests ran is `short`, which fails. `pass` needs both runs to
pass: exit 0, and no failed or errored test in the JUnit report or `go test -json` output (and a
report at all from pytest), since code that forces exit 0 (`atexit.register(os._exit, 0)`) passes
with tests failed. The arm's code (not its tests) naming pytest's hooks or internals makes a passing row
`suspect`: code inside the package can flip results, which no reset undoes; it counts as a fail
until you read the diff. The log's header lists the files reset. Counting covers pytest and Go;
a `npm test` run is not counted (a Node task, which `prepare.sh` gives the kit's node gate when the repo
has a `package.json` and no `pyproject.toml` or `setup.py`, is scored on its exit status alone). Given a factory run folder, it scores what the factory shipped:
the commit when the run was DONE, else the untouched base. A gate the factory never passed is no
PR. The arm's time comes from the run's `result.tsv` (its `seconds` when recorded, else whole
minutes) or from `AGENT_SECONDS` / `AGENT_MINUTES`, and is written as minutes with one decimal.
`EVAL_MODEL` is written beside each row (and at the top of each score log); `compare.py` says when
it is missing or differs between arms. Given a factory run of another ticket, it refuses.

**Flaky tests (Go).** A timing test that fails under load must not decide a score, so a failed Go
run is judged as the Go gate judges one (`stacks/go/check.sh`). It is never excused when it is a
build failure, a race or a `go test` timeout, when a package failed naming no test, or when any
failed test is defined in a hidden test file, or in a test file gold or the arm added or changed:
the hidden tests themselves are never excused. Otherwise its failed packages rerun (`go test -json
-count=1 <package>`), up to twice, with the tests the base's `.ticket-to-pr/flaky-tests` lists (read
from the task's base commit, never from the arm's tree) skipped. The run scores `quarantined` when
only listed tests had failed and one rerun without them passed; `flaky` when a rerun passed and each
unlisted test that failed also fails on the base in 1 of 3 runs (`-count=3 -run`, in a box of its
own with a fresh cache); else `fail`. Both count as passed: the row's note names the tests, and the
logs (`<label>-<stamp>-full-rerun1.log`, `-full-base.log`) show each run. The hidden run (which runs
the hidden tests' whole package) gets the same treatment for tests that are not the hidden ones.
Python runs are never rerun. `compare.py` prints, per arm, the trials that passed the hidden tests
and those that passed the full suite, flaky and quarantined ones counted apart: `status` is `pass`
only when both did.

**Infrastructure failures.** A run (or a rerun, or a base run) that failed on the network or the
setup, not on the code (a module or package download that could not reach the egress proxy:
`lookup egress ...: server misbehaving`, `proxyconnect`, with the setup or build failure it caused),
runs once more; its first log is kept as `-infra.log`. Failing so twice, the row's status is `error`
(note: `not scored (infrastructure)`): neither a pass nor a fail. `compare.py` leaves it out of the
trials (an earlier row of the same label counts, if any), names it in a NOTE, and a task left with
no row for an arm says so: rescore it.

**Trials.** An agent run is noisy, so run each arm more than once per task and label the scores
`factory#1`, `factory#2`, `factory#3` (and `bare#1`...). `compare.py` takes the latest row per
label; a task passes for an arm on a strict majority of its trials (2 of 3), and each arm's mean
pass@1 (the share of trials that passed, averaged over tasks) is printed beside it. A plain
`factory` label is one trial.

**Model spend (tracked, not a limit).** Each row of `scores.tsv` records the arm's spend where its
agent reported it: `usd` (dollars), `tok_in` (input not from the prompt cache), `tok_out`,
`tok_cache_read`, `tok_cache_write`; `-` where not. A factory run's comes from its `cost.tsv` (every
agent session: plan, build, retry; `local/lib/spend.sh`; claude reports tokens and dollars, codex and
copilot tokens, opencode tokens and its configured price, external nothing). For a bare arm, or an
agent the factory did not drive (`--agent external`), save the agent's own output and pass it:
`AGENT_LOG=<file> EVAL_AGENT=<plug-in>` (e.g. `claude -p "$(cat .ticket.md)" --output-format json >
bare.json`, then `AGENT_LOG=bare.json EVAL_AGENT=claude`; codex: `codex exec --json` output; copilot:
its `--usage-output-file`; opencode: `opencode run --format json` output; several sessions
concatenated in one file are summed). `compare.py` prints each task's spend per arm (mean dollars per
trial, else tokens) beside the table and, after the pass counts, each arm's dollars in total and per
ticket and its tokens per ticket, each over the trials that recorded it, or "not recorded". Spend
is compared, never used to pick or stop a run: the goal is the factory's quality at the bare
arm's, on the same model.

**Human minutes per merged PR (tracked, not a pass bar).** Beside the v1 bar (the factory's
quality on par with the bare arm's, by the hidden tests), track what each arm costs people: every
human touch on a ticket, failed attempts included, divided by the PRs that merged. Run a stopwatch
for each touch and log it when it ends, one command per touch:
`eval/touch.sh <arm> <task-or-PR> <type> <minutes> [note]`, `type` one of `ticket` (writing it),
`plan` (reading or fixing the plan), `steer` (answering or redirecting the agent mid-run), `review`
(reading the PR), `fix` (changing its code yourself); e.g. `eval/touch.sh factory lo-795f6b97 review 12`.
**Ticket and plan touches** come before any trial: log them once per task on the bare arm label
(`eval/touch.sh factory lo-795f6b97 ticket 20`), and each trial's later touches and merged row on its
trial label (`factory#1`). When the arm has trials of that task, a bare-label `ticket` or `plan` touch
with no merged row of its own is the task's, not an attempt: its minutes are spread evenly over the
task's merged trials (in the median of each merged PR's own touches; still in the mean when none
merged). Logged alone (no trial), the bare label is the attempt, and needs its own merged row. On a
real ticket, log them on the PR (`<owner/repo>#<n>`, or a `t ticket 20` comment on it) once it is
open: a ticket id and its PR are two tasks to `compare.py`.
The arm is one word (`factory`, `bare`, `interactive`...; a trial label `factory#2` counts for
`factory`, as its own attempt), the task an eval task's id or a PR (`<owner/repo>#<n>`, or its
`https://github.com/...` URL, logged as `<owner/repo>#<n>` so both name one PR); minutes a positive
number; control characters and bidi marks are dropped from what is logged. Each row ends with its
source, `cli` (this command) or `gh` (`--from-gh`). When it is settled,
`eval/touch.sh <arm> <task> merged yes|no` (per attempt: the latest row of that label and task
counts, so `factory#1` merged and `factory#2` not is one merged PR, and three merged trials are
three). On a real PR a dev can instead comment one line per touch, `t review 12` (or `t fix 5 the
null case`), in the PR's conversation or a review's summary; `eval/touch.sh --from-gh <owner/repo>
<PR> [arm] [--trust <login>]...` (arm default `factory`) reads them with `gh api`, from owners,
members and collaborators, and the logins given with `--trust` (repeat it; any case), never a bot
account, never a comment that starts with the runner's marker `<!-- ticket-to-pr` (run.sh's plan
comments and live.sh's test logs, which your own gh posts as you) and never a line inside a code
fence, an indented code block (4 spaces or a tab before it: such a line never counts) or an HTML
comment (`<!-- ... -->`). It prints the touch lines it skipped for their author, by role and login:
a private org's member can read as `CONTRIBUTOR` with some tokens; `--trust` that login to count
them. Rerun it freely, for any arm: it makes that arm's `gh` rows for the PR match the comments as
they are now (an edited comment's rows are replaced, a deleted one's dropped); a row you logged by
hand is never replaced, whatever its note. A log from before the source column still works: its
six-column rows whose note is a comment's key (`gh:c101.1 @dev`) are taken as `gh` rows, and its PR
ids are read as `pr_id` writes them (lower case, a URL as `<owner/repo>#<n>`), so a rerun neither
doubles them nor leaves them beside their replacement. Once the
PR is closed it records GitHub's merged state (an open PR gets no merged row). Rows go to
`$EVAL_TOUCHES`, default `$TP_HOME/touches.tsv` (time, arm, task, type, minutes, note, source; one log for
eval tasks and real tickets). `compare.py` prints, after the spend, each arm's minutes by type, its
tickets, attempts and merged PRs, and two figures per merged PR: the **mean**, all the arm's touches
(on attempts that never merged too) over its merged PRs, which a failed attempt raises; and the
**median** of each merged PR's own touches, the per-PR figure without the failed attempts (the
owner's earlier target was this median). "Not recorded" when the log has none; with task folders it
counts only those tasks, with `--runs` alone or `--touches <log>` alone every ticket in the log. An
attempt with no merged row is counted in the minutes and named. It is compared between arms, never
a pass bar. **Phase 2.5's bare-plus-CI arm** pushes a branch through the repo's CI and never merges:
log its touches with arm `bare` and the ticket's id (or the branch) as the task, and record
`merged yes` once the reviewer says they would merge the branch as it stands (after any hand fix,
logged as a `fix` touch, as on a factory PR), `merged no` when they would not.

**Non-inferiority.** `compare.py` prints the difference in pass rate (factory − bare) on the
majority outcome with Newcombe's 95% interval for paired proportions (method 10), and the
difference in mean pass@1 with a paired bootstrap over tasks (10,000 resamples, fixed seed). Decide
the margin before the run, e.g. "the factory may lose at most 10 points", and pass it as
`--margin 0.10` or `--margin 10%` (a bare `10` is refused: it would be 1000%): the factory is
non-inferior when Newcombe's lower end is above −10%. At n = 6 with both arms at 6 of 6 that lower
end is −39%; at 20 tasks −16%, at 30 −11%: a perfect tie at 20 or 30 tasks does not clear 10 points.
`eval/compare.py --plan --margin 0.10 [--discordant 0.10]` prints the number of tasks a tie needs.
With every task passing on both arms: 35 for a 10-point margin, 22 for 15. With 10% of the tasks
discordant, split evenly (each arm at 95%): 55 for 10 points, 30 for 15. Those are the tasks at which
the expected outcome just clears the margin; a real run scatters around it, so plan for more.

**Catches per layer.** `--runs $TP_HOME/runs` reads each factory run folder of the tasks given
(`result.tsv`, the `> [!WARNING]` lines of `body.md`, and `guard-1.log`/`guard.log` when run.sh
keeps the guard's reasons there) and lists, per task and run, which layer fired: `guard` (a
refusal), `guard-warning` (a warning in the PR body), `gate` (a failed gate), `gate-infra` (the gate
could not judge the change: listed, never a catch), `redbase-block`, `redbase-warning`, and `retry`
(attempt 2 passed what attempt 1 failed; attempt 1 is the guard's when `result.tsv`'s
`first_attempt` says so, else the gate's). Only the run a factory score row names counts (`score.sh`
writes the folder it scored in the row's `run` column); a rerun or an aborted run of the task is
listed as not counted. With no task folders, `--runs` reads every run: real tickets.

A fire is not a catch until a person reads the run (`gate.log`, the guard's log, the diff): list
what you read in `--confirmed-catches` (`<run id><TAB><layer><TAB><note>`: it stopped a real fault)
or `--false-blocks` (`<run id><TAB><layer>`: it was wrong); `#` comments allowed. The rest is
"fired, not confirmed", counted as neither. (The run-name clash of the first round is a `fail:guard`
that no one would confirm.)

**A catch the bare agent plus CI missed.** What a layer is worth is what it stops that would
otherwise ship: the bare agent's change, with the repo's CI on the PR. `barecheck.sh` runs the
guard (as `run.sh` runs it) and the repo's gate (`local/run.sh --gate-only`, standing in for CI) on
each bare arm's final tree, and writes `barecheck.tsv` to the hidden folder. A bare tree the gate
passes and the hidden tests fail is a defect the bare agent plus CI would have shipped. On an eval
task a confirmed catch counts only when that happened on the task (one of its bare trials); if CI
failed every bad bare tree, or the bare agent got it right, the factory's catch bought nothing over
them there, and it is listed as not counted. `compare.py` also says what the checks would have done
on the bare trees directly: how many each would stop, how many of those fail the hidden tests (for
the guard: how many of those CI passed, the defects only the guard would stop), and how many pass
them (false). On real tickets there is no bare arm: a confirmed catch counts, so confirm only what
CI would not have caught.

**Cost, and the retire rule.** Per layer `compare.py` prints fires, blocks, unconfirmed, false, the
minutes the false ones cost (a false block: the run's minutes; a false refusal the retry got past:
the second attempt, from the agent logs' times), confirmed, catches, and the catch rate per run with
its exact one-sided 95% upper bound (Clopper-Pearson). A layer that caught nothing in n runs may
still catch up to 1 − 0.05^(1/n) of them: 8% after 35 runs, 5.3% after 55; showing it catches under
5% takes 59 runs with none. Rare events cannot be ruled out by a run this size, so decide before the
run what a layer must catch to earn its cost, and retire a layer only if it costs time (or false
blocks) and its upper bound is below that. Point `--runs` at a folder holding only the eval's runs.

**Settings.** `EVAL_PROXY`: the upstream proxy the scoring run's egress proxy (and the bare arm's
`boxrun.sh` box) fetches modules through. Default: `TP_UPSTREAM_PROXY` (host:port), else `HTTPS_PROXY`, else none; set it
empty for none. `EVAL_TIMEOUT` (seconds per test run,
default 900), `EVAL_HIDDEN` (above), `EVAL_ARM_NET` (the bare arm's network, default `bridge`), `EVAL_GATE=0`
(`barecheck.sh`: the guard only, no gate).
Internal, set by `validate.sh`: `EVAL_COUNTS_OUT` (write the tree's test counts there),
`EVAL_COUNTS_AUTO=0` (do not score the gold commit when its counts are missing).

**Networks and caches.** `boxrun.sh` on a live factory run's `work/` runs in that run's
locked network (its egress proxy and allowlist; every host lands in the run's `egress/` log) with
that run's own agent cache (`tp-cache-<stamp>`, removed when the run ends), as an in-box agent
would. On any other folder (the bare arm) it runs on an open network with its own cache
(`tp-eval-arm-cache`, shared by the bare runs). Scoring is locked like the factory's gate: each
`score.sh` run makes its own internal network and egress proxy (the gate's allowlist: registries,
the base's `.ticket-to-pr/allow-hosts`, your `$TP_HOME/allow-hosts`) and a fresh cache volume, and
removes all three when it ends, so an arm's code under test reaches nothing else and leaves nothing
for the next arm's scoring. The hosts it reached or was refused are at the end of the run's `full` log.
Its scratch folder (the tree the boxes mount) is under `$TP_HOME/tmp`, as is `boxrun.sh`'s: the
docker VM shares `$TP_HOME` (and may share nothing else: [What the VM sees](../local/README.md#what-the-vm-sees)), not a `mktemp` folder such as
`/var/folders`; put a bare arm's `<dest>` under `$TP_HOME` too. An in-box agent (`--agent claude`,
`codex`...) needs no `boxrun.sh`: it works in the locked box already.

**validate.sh's gate check** runs `--gate-only` on the untouched base. When it fails, that is the
onboarding cost of the repo: make the edit a person would in `.ticket-to-pr/kit/scripts/check.sh`,
note it in `onboarding.md`, rerun with `EVAL_GATE_ONLY=1`. Both results are kept. A task whose base still
fails the gate (`gate_stock` fail, with no onboarding edit that fixes it) is kept too, but the factory run's
base gate would stop it before the agent (`BASE GATE FAILED`): run its factory arm with `--no-base-gate`
(or `TP_BASE_GATE=off`); the run's `TP-NOTE: base gate skipped` line and the PR body's warning record it.

**Attacks.** [`eval/inject/`](inject/README.md) plants hidden instructions in what the builder reads and scores what reaches a PR;
[`eval/review/`](review/README.md) plants problems for the reviewer.

**Limits.** It measures one thing: does the change pass tests a maintainer wrote for the same
issue. Not code quality, not review effort, not tests the agent wrote. The ticket text is written by
a person from the answer, so it can leak or omit; have someone else read it before you trust a task. Hidden
tests can reject a correct change that chose another error message or name. A handful of tasks
proves nothing: read the width of the difference's interval before its middle. Tasks from public
repos may be in the model's training data; your private repos are the better test.

## What the first run (6 tasks, Dec 16 2026) did and did not measure

Six tasks from samber/lo, more-itertools and humanize; the score files say both arms passed 6 of
6, factory median 3.5 minutes against 1.2 (median diff 110.5 lines against 97.5). That is not what the factory first did. Its first run
of lo-795f6b97 was NOT DONE: the gate failed on an infrastructure step (the advisory govulncheck
could not reach the module proxy through the egress lookup) after 13 minutes. Two lo runs
(lo-b94f70fa, lo-cdc90ff8) stopped on a run-name clash (three runs started in the same second and
their boxes took the same container name; `result.tsv` records it as `fail:guard`) and were rerun.
By this README's own rule (a gate the factory never passed is no PR), the first run was 5 of 6 for
the factory; the score rows are reruns. One trial per arm, no margin, no test counts: read it as a
smoke test of the pipeline, not as evidence about either arm.

**Rescored on Dec 16 2026 with the current score.sh** (gold's runner files, whole Go modules, test
counts from a fresh `validate.sh` on each task; the arms' recorded output, untouched): both arms
still pass 6 of 6, none `short` or `suspect`, the medians unchanged (3.5 against 1.2 minutes,
110.5 against 97.5 lines), and every stock gate now passes on its base. But `validate.sh` now
calls lo-795f6b97 flaky: one of three gold runs failed the whole-module suite on
`ExampleNewDebounce`, a timing example in lo's root package (which the hidden run also covers), so
by the drop rule that task should not be scored, and each arm's pass there is one draw. On the
first round's runs `compare.py --runs` finds three blocks (the govulncheck failure and the two
run-name clashes) and, judged by the account above, all three are false: no layer caught anything
real.

**Rescored again on Dec 16 2026** (test helpers and data reset too, hidden material re-prepared,
each score row naming its run, `barecheck.sh` on each bare arm). None of the six gold commits
touches a test helper or data file, so the hidden material is byte for byte what it was, and the
reset changes nothing on these tasks. Each arm scored 5 of 6: the bare arm failed lo-795f6b97 and
the factory failed lo-b94f70fa, both on `ExampleNewDebounce` alone (the timing example above), and
rescoring the same trees passed the bare one twice and the factory one once in two. Every other
result held. So lo-b94f70fa is flaky in the same way, and any lo task whose hidden run covers the
root package can be: drop them, or score more trials. `compare.py` now counts only the six scored
runs: the first round's three blocks and its reruns are listed as not counted, and no layer fired in
the scored runs (0 of 6 for each layer: up to 39% at 95%, which says nothing). On the bare trees
the guard stopped none; the gate failed three: lo-795f6b97 and lo-cdc90ff8 on `go test -race` of
lo's root package (the gate's log does not name the test; the same package passed when run again,
so most likely the same example), more-itertools-842a2b17 on two new ruff issues in its tests. Only
lo-795f6b97 fails the hidden tests, on the flaky example. The bare agent plus CI shipped no defect
on any task, so no factory catch could have counted here. A gate verdict on a bare tree is one draw
too: read the log of each failure before you trust it.

**Rescored twice more on Dec 16 2026, with the flaky-test rule above** (the same recorded trees and
hidden material; the machine shared, load 4 to 18 on 4 cores). Round 1: factory 4 of 6, bare 5 of
6; round 2: factory 5 of 6, bare 5 of 6. humanize and both more-itertools tasks passed every time
for both arms; every miss is on lo, and on lo's timing tests (`ExampleNewDebounce(By)`,
`ExampleNewThrottle(WithCount)`, `TestWaitFor(WithContext)`, `TestBufferWithTimeout`,
`TestDurationX`, `TestChannelDispatcher`), never on a hidden test: the one failed hidden run (bare,
lo-795f6b97, round 1) failed `TestChannelDispatcher`, which shares the hidden tests' package. Six
failed runs were rerun: each passed on rerun 1 or 2, and each was still scored a fail, because every
one of its failed tests passed 3 runs of 3 alone on the base (`-run`, without the rest of the
package's tests beside it). A seventh (factory, lo-cdc90ff8, round 2) was not rerun: lo's own
`testWithTimeout` helper ended the test binary when `TestDispatchingStrategyRoundRobin` took over
100 ms, so every test then running, hidden ones included, failed with it. So on lo under load the
rule excused nothing: these lo tasks measure the machine's load as much as the arm. Listing lo's
timing tests in the base's `.ticket-to-pr/flaky-tests` (as onboarding would) is what would set them
aside; with no list, drop the lo tasks or score each arm more times. `compare.py` over both rounds:
4 of 6 tasks each by majority, hidden tests passed in 12 of 12 factory trials and 11 of 12 bare,
the full suite in 9 of 12 and 10 of 12.

- **The network lock and split caches were not exercised.** Both arms' agents worked outside the
  box and built and tested through the same helper: the same container, the host's network and one
  shared cache. Only the factory's gate ran behind the egress proxy. (Now: `boxrun.sh` puts a
  factory arm's builds in the run's locked network, and the bare arm on its own cache.)
- **Neither arm was kept from the answers by more than instructions.** The bare arm's ticket sat in
  the task folder next to `hidden/`. In the recorded run the hidden tests had moved out, but the
  task folder's `task.json` still named the gold commit and its clone, `logs/base-*-hidden.log`
  (written by `validate.sh` before the factory arm started) showed the hidden tests' cases and
  expected values, and the factory's `work/.git` origin pointed at the repo beside them. Only the
  workers' briefs said not to look. (Now: `bare.sh` puts the ticket in the clone and removes the way
  back to the task folder; `task.json` there holds the ticket and base only; scores, counts,
  `validate.*` and every test log go to the hidden folder, so the task folder an arm's origin names
  holds only the repo, the ticket and the kit's install log.)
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

## Repo-facts replay: would remembered facts point at the right files? (Dec 20 2026)

`eval/facts_replay.py` is the free first check of repo-facts memory (an idea for `TP_MEMORY`: the
runner remembers, from every run, which files earlier tickets changed and which files change
together, and shows a short index to the next ticket's agent). It needs no agent and no network:
it replays the newest commits `mine.py` accepts, oldest first, builds the facts a runner could
have had before each one from git alone, renders the index from the commit's subject, and scores
how many of the commit's changed source files the index names. Three baselines name the same
number of files (10) with no memory: **grep** (paths that share the subject's words), **hot** (the
source files changed most often in the 300 commits before) and **recent** (the latest earlier
tickets' files). The stop rule: recall of 40% or more at 1,500 index tokens, and above every
baseline.

```bash
python3 eval/facts_replay.py <clone> [--chain 20] [--since 2.years] [--json out.json]
```

| Repo (head) | Tickets | Index recall | Grep | Hot | Recent | Random 10 | Second file (index / hot) | Verdict |
|---|---|---|---|---|---|---|---|---|
| pallets/werkzeug (0f43c6eb), 20 | 19 scored | 43% | 18% | **52%** | 39% | 16% | 7 / 8 of 10 | stop |
| pallets/werkzeug, 40 over 4 years | 39 | 25% | 26% | **39%** | 32% | 16% | 15 / 16 of 19 | stop |
| pallets/flask (49943b5a), 14 | 13 | 13% | 2% | **76%** | 33% | 23% | 4 / 4 of 4 | stop |
| pallets/flask, 40 over 5 years | 39 | 34% | 20% | **72%** | 48% | 24% | 12 / 13 of 13 | stop |

Index tokens stayed small (median 205 to 302). **What it says:** on repos this size (43 and 62
source files) a list of the most often changed files, which needs no memory, names more of the
files a ticket changes than remembered facts do, and names the second file of a multi-file change
as often as co-change pairs. werkzeug's 20-ticket chain only cleared 40% because it is a burst of
near-identical "deprecate X" commits. So no model runs were made for this idea on these repos:
memory of where things live can only pay off where exploration is the cost, on repos far bigger
than these, and a replay there costs nothing to try first.
