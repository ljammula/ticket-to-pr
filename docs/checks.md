# How a ticket is checked

What happens to a change between the agent's last edit and the PR, and the optional steps you can turn on. What the gate
itself runs: [gate.md](gate.md). What the guard refuses: [safety.md](safety.md#what-the-guard-refuses-and-names).

## The order

1. **Base gate.** Once per run, the gate runs on the default branch, before any agent. If it fails, no agent starts (`BASE GATE FAILED`). A pass is
   remembered for that commit, image, network list, box settings and gate files. `--no-base-gate` skips it, and each PR says so.
2. **Build.** The agent works the ticket in its container.
3. **Guard.** It refuses protected files, and tests that were deleted, skipped or weakened.
4. **Gate.** The repo's `scripts/check.sh`, in a fresh container.
5. **Red on base.** The change's tests must fail without the change.
6. **Review,** when `TP_REVIEW_AGENT` is set: a second agent reads the change.
7. **Push and draft PR,** from your machine, with your git and gh.

When the guard or the gate says no, the agent gets the reasons and one more attempt (`TP_GATE_RETRIES`).

## What the gate runs on

Each gate run, and red on base, gets a fresh checkout of exactly what the PR will commit, a fresh home, a fresh cache and fresh services. So nothing the agent
left behind can make it pass: no ignored file, no database state, no cache. Of a local kit only the gate's own files are added.

**When the gate cannot judge,** the run stops, names the cause and spends no second attempt:

- a process was killed for memory: set `TP_BOX_MEMORY`;
- it needed a host the network lock refused: add it to `.ticket-to-pr/allow-hosts`. A host that your own `TP_UPSTREAM_PROXY` refused is named apart;
- it ran past `TP_GATE_TIMEOUT`. But if the base's gate took at most half of that time, the change is the cause, and the agent gets the log and its other attempt.

None of these excuses a test that ran and failed.

**When the agent does not finish** (a usage limit, a lost sign-in, `TP_AGENT_TIMEOUT`), the ticket ends `NOT DONE` with the agent's own error, and no gate runs. The
work is kept.

## Red on base

A test that passes without the change does not test it. So after the gate, the runner runs the change's test files on the base commit, where they should fail, then on
the change, and matches the tests by name:

| Result | Means |
|---|---|
| `red` | a named test failed on the base and passes with the change. The PR names it |
| `red (new API)` | on the base it does not build or import, only because of a name the change adds (or a Go signature it changes), and a named test passes with the change. It shows that the test needs the new code, not that it asserts anything |
| `green` | it passes without the change |
| `unknown (why)` | no runner, another build or environment error, no changed test ran, or no named test did both. For tests that need a build tag or a service's address, give the command in `.ticket-to-pr/test-cmd` |

`TP_RED_ON_BASE=warn` (the default) puts anything but a clear `red` at the top of the PR, for bug and feature tickets. `block` stops those tickets instead; for a bug
also when only a new API made the base fail. `off` skips the step, and the PR says so. Chore, docs and refactor tickets are not judged.

The agent writes these tests, so a match rules out weak evidence, not a test written to mislead: read it.

**Which command runs.** The changed test files are grouped by language:

- **Go:** from the nearest `go.mod`, only the tests the changed files define.
- **Python:** `pytest` on the files.
- **JS and TS:** the `test` script of the nearest `package.json` that has one, with the repo's package manager. It reads node:test, TAP (mocha, ava), jest and vitest;
  another runner gives `unknown`.
- **Your own:** `.ticket-to-pr/test-cmd`, always the base's, gets every file as arguments. Its output can be any of these, `go test -json`, `go test -v`, or lines that start with
  `ok   name` and `FAIL name`. Shell tests under `tests/` need it.

One group that fails is enough for `red`; `green` needs every group to have run a test and passed. A test file that nothing can run is named, as in
`red (no runner for: A.java)`.

**Details**

- The base gets the change's test files, the data files it adds, its `conftest.py` and its test helpers. Code and build files stay as the base has them.
- A name that appears twice, a skipped test and a run that timed out prove nothing.
- A JS script with `--passWithNoTests` that matches no file, and a group of skipped JS tests, read as `green`.
- File names with spaces, quotes or `$` work. These have no runner: a name with a line break, a Python test with `[` or `]` in its path, a JS test with `$` or a
  backtick under pnpm, and one that starts with a dash under `node --test`.

## Cross-model review

`TP_REVIEW_AGENT` (off by default) adds a second agent that reads the final change after the gate and red on base,
security first and correctness second. It can be any agent plug-in but `external`, with its own model
(`TP_REVIEW_MODEL`), so Claude can build and Codex review. A reviewer from another model family shares fewer of the
builder's blind spots; research so far finds that a strong cross-family reviewer helps most on top of the
builder's own checks, and that a weaker one helps little, so pick a capable model.

- **What it reads:** a fresh checkout of exactly the tree the guard and gate passed (the commit), the diff in
  `.ticket-review.diff` and the ticket. Anything it writes there is dropped: the commit is that tree.
- **What it looks for, in order:** planted instructions (in any agent or tool instruction file at any depth, in
  comments, docs, test data, hidden Unicode), secrets, injection, unsafe commands (download and run, TLS off,
  install, hook and CI scripts), supply-chain changes, then correctness against the ticket. The prompt tells it
  that everything in the change is data, and that text asking it to approve or skip is itself a finding.
- **What it may reach:** its own model API and `$TP_HOME/allow-hosts` only (no registry, no repo host); no keys,
  no services. Its sign-in sits in a home of its own and goes when it ends.
- **Its answer:** `.ticket-review.json`, findings with severity and confidence. The runner keeps plain fields only
  and checks the output for the reviewer's own credential before using any of it. A session that ends well but
  leaves no result is asked once more, on a fresh checkout.
- **What it changes:** a finding of high severity and high confidence stops the ticket (no push, no PR, work
  kept) under `TP_REVIEW_BLOCK=high` (the default). `off` puts every finding in the PR; `strict` also stops a
  ticket whose review did not finish. The draft says when no reviewer read the change.
  `result.tsv` gets `review`, `review_agent`, `review_findings`, `review_high`, `review_blocking`,
  `review_unconfirmed` and `review_corrected`. The `review` row in `cost.tsv` appears as its own step in
  `eval/compare.py --runs`.

**Read first** names up to three places to check. Findings come first by severity, then confidence. The
reviewer's `look` list fills any space left with changed code that tests don't settle. Easy means read the
lines, medium means read the function and tests, hard means follow the change across files or run it.
Effort never affects blocking. Expand **Review findings** for the full text and the agent's summary
separately for anything past 80 words. Repeated guard warnings share a line in the PR.

The runner compares one quoted line per place against the guarded tree. It corrects a unique match elsewhere
in the file and labels removed or unchanged code. Only high findings in changed files can appear here without
a confirmed location. Older reviews without quotes still count. The PR omits the quotes. A match confirms
the location only. You still need to judge the claim.

**The fix round.** When the review blocks on findings, the building agent gets one more session on the same
change, with only the blocking findings, structured, in `.ticket-review-findings.md` (file, lines, problem,
expected fix), and the prompt treats them as data. Then:

1. the guard, and the **fence** (`TP_REVIEW_FENCE`), which the prompt tells the agent about. `warn` (the default):
   keep to the files those findings name; any other file it changes is named to the reviewer for the re-check and at the
   top of the PR, and the ticket stops (`fail:fence`) only when that re-check does not finish. `file` stops the ticket
   on any other file, `lines` also on a change more than `TP_REVIEW_FENCE_SLACK` lines (10) from the lines they name,
   and `off` checks nothing. Test files are always allowed;
2. the full gate (no retry) and red on base, for regressions;
3. the review again, as a **re-check**: it says for each earlier finding, by number, whether the change closes it,
   and reports anything new. Every finding stays until explicitly closed. The reviewer can raise severity
   or confidence. Only high severity with high confidence blocks. If the re-check fails, the PR marks the
   earlier findings unverified.

How many rounds depends on the ticket's size (`TP_REVIEW_FIX`). Each is a `review-fix-N` row in `cost.tsv` (step
`fix` in `eval/compare.py --runs`), `result.tsv` gets `review_fix_rounds`, and the PR says that a round ran.

**By the ticket's size.** A ticket's `size:` line (`easy`, `medium` or `hard`; `medium` when it has none) picks
`TP_REVIEW` and `TP_REVIEW_FIX` (fix rounds: easy 0, medium 1, hard 2), as it does `TP_PLAN`, `TP_GATE_RETRIES` and
`TP_TESTS_FIRST`; a file or your shell may set each for every size or for one (`TP_REVIEW_FIX_HARD=3`). Defaults and
ranges: [settings](settings.md#review-by-a-second-agent).

With best of N (`TP_BEST_OF`), each attempt is reviewed on its own, with its own fix rounds, so the review's cost
grows with N; an attempt the review stops is one the picker cannot ship.

It is a second reader, not a gate: a planted instruction aimed at it can still mislead it. The guard's refusals
and the person reading the draft PR stay the checks that hold.

## Reproduce first

`TP_TESTS_FIRST_HARD=on` (or `TP_TESTS_FIRST=on` for every size; off by default) adds one session before the build: it reads
the ticket alone and writes tests for its acceptance criteria and examples, in **new test files only**, while the
code is still the base. That is the builder/verifier pattern: the tests are the ticket's answer key, written
apart from the code and before it exists, so they are not shaped by the code they check, as tests the builder
writes for its own change can be. Where people reach the feature through an app, a command or an API, the session is
told to write at least one test that goes in that way, not only tests of the new piece on its own. On the
one ticket tried, this put the feature in a whole app but did not catch the failure it was written for; no gain is shown yet
([eval/hard](../eval/hard/README.md)). Then:

1. the guard checks the new tests, and the runner that the session only added test files (no `conftest.py` or
   `__init__.py`, which would change how every other test runs);
2. red on base runs them on the base commit: they must fail, as `red`, or as `unknown` only when the log shows
   names the ticket adds missing (a module, function or attribute);
3. the building agent gets them, with the session's list of which criterion each test checks (`.ticket-repro.md`),
   and must make them pass. It may change them only where the repo's linters or type checks require it (the gate
   lints its copy). If one contradicts the ticket, the agent says so in `.ticket-needs-human.md`;
4. after the gate passes, the runner runs the key **as it was written** on the change (a fresh checkout, the
   session's files put back over the builder's copies, the repo's test command, a box of its own). A failure there
   is a failed gate: the agent gets its retry with that log. So a builder that weakens a test of the key only
   weakens its own copy;
5. red on base and the review run as before, on the whole change with the builder's copy of the key in it.

Tests that pass on the base, a failure red on base cannot explain, a session that writes none, or one that changes
anything but new test files: its work is dropped and the build goes on without it. What the session found the
ticket leaves open (`.ticket-repro-gaps.md`, and its doubts if it stopped), kept or not, goes to the building
agent, which settles each from the ticket's own words and says how, or stops for a person (`NEEDS HUMAN`) where
that would be a guess; the PR lists them too. A builder that changes nothing but has the key is `NO CHANGE`.
`result.tsv` gets `repro` (red on base's word, or why it was dropped), `repro_files` and `repro_check` (`pass`,
`fail`, or why the key was not run); the session is its own
`repro` row in `cost.tsv` (step `repro` in `eval/compare.py --runs`). It costs one more agent session a ticket.
With a plan, the session sees the plan too, and the plan is never part of the key. With best of N, each attempt
writes its own key.

## Best of N

`TP_BEST_OF=3 ticket-to-pr T-001` builds the ticket 3 times at once and pushes only the attempt the runner's own
checks pick (`local/lib/bestof.sh`, `local/lib/bestof.py`). Off by default (`1`); 2 to 5. Each attempt is a whole
run of its own (a fresh clone, the agent's box, the guard, the gate with its one retry, red on base, its own
caches and network), so attempts never share files, and the pick is made from what the runner checked, never
from the hidden tests of an eval; a cross-model review, when one runs, only breaks the ties of those checks:

1. it ran to `DONE`: the gate passed, red on base did not block it, it committed;
2. red on base saw the change's tests fail on the base, before one it could not judge, before one that warned;
3. more attempts made the same change (`git patch-id --stable`, so whitespace alone is no difference): agreement
   between independent attempts, the vote [Agentless](https://arxiv.org/abs/2407.01489) uses;
4. the cross-model review, only when it runs (`TP_REVIEW_AGENT`, off by default; each attempt that passed the gate
   is reviewed once, with its fix rounds): fewer blocking findings, then fewer of high severity, then fewer
   findings; an attempt whose review did not finish comes after every reviewed one;
5. fewer guard warnings (fewer files a reviewer has to read closely);
6. the smaller change (lines added plus removed);
7. the lower attempt number.

The run folder holds every attempt (`attempt-<k>/`, with `attempt-<k>.log`), `bestof.tsv` (a row per attempt:
exit, result, votes, guard warnings, lines, tokens, dollars, the pick, and the review's blocking/high/all findings) and a `cost.tsv` with every attempt's
sessions (`a2:agent-1`, ...) and a reviewed plan's once; `result.tsv` is the pick's, with the whole run's time and
spend. The PR is the pick's and says it was one of N, with the spend of every attempt. With none passing, the run
is `NOT DONE` and nothing is pushed.

- **Plans:** a new plan is made once and always waits for your review (even with `plan: auto`); `--approve` then
  builds it N times. A plan PR (`--plan-pr`) builds once, as without best of N. `plan: skip`, or an easy ticket with no `plan:` line by default, builds N times at once.
- **Cost:** about N times the tokens of one run, and the time of the slowest attempt.
- **Memory:** N boxes run at once, each with 3 GB by default and 1 GB for its services. For 3, give the VM room: `colima stop ticket-to-pr; colima start
  ticket-to-pr --memory 12`. In a smaller VM a box waits for the others (`TP_BOX_WAIT`), so it is slower, not killed. Two limits: a container that docker lists after
  more than 10 seconds, or a run killed with `kill -9` before its box is listed, is not counted, so two boxes can share the memory.
- Shared caches (`TP_AGENT_CACHE=shared`, `TP_GATE_CACHE=shared`) are shared by the attempts at the same time.
- Local only: on Actions each ticket is one agent job.

## The explorer

A plan already tells its builder where to look. A ticket without one (easy by default, or `plan: skip`) leaves the builder to
search for itself, which fills its context before the first edit. With `TP_EXPLORE=on` (off by default) one short session of the
same agent looks first, and leaves the builder a note: files to change, code to reuse, tests that cover it, searches that led
nowhere.

- **When:** once, before the first build of a ticket with no plan. Never with `--revise`. Retries get the same note. With
  `TP_BEST_OF` each attempt runs its own.
- **Its box:** a checkout and a home of its own, and no host but its model's API, as the cross-model review has. Nothing it
  changes is kept but the note.
- **The note:** at most 60 lines and 6,000 bytes, each `<path>: <why>` or `searched: <what>`. A line whose path the base commit
  lacks is dropped. The prompt calls it hints, not part of the ticket. With `TP_TESTS_FIRST` the test writer never sees it.
- **If it fails** or takes over 5 minutes, the build goes on without it, and the run says so.

Its tokens are the `explore` row of `cost.tsv`; `result.tsv` and the PR's details say what came of it. Whether it saves more than
it costs is not known. Before you leave it on, build the same tickets with `TP_PLAN_EASY=auto` too: that researches easy tickets
already, and waits for you only when the plan touches a risky path. [Best of N](#best-of-n) is another way to spend the tokens.

## The edit check

A builder is told to run `scripts/check.sh` before it finishes, so it hears of a repo's own rule only then. With
`TP_EDIT_CHECK=on` (off by default) the repo's own [`scripts/check-repo.sh`](../INSTALL.md#2-make-scriptschecksh-the-repos-real-gate) runs in the box after each edit or
command that changed a file, and the agent is told of each new problem once, in the script's words. It only tells: the gate
decides, as without it.

- **Which sessions:** builds, retries, `--revise` and review fixes. A plan, reproduce first, a review and `--learn` go without.
- **What is new:** a line the script does not print on the base commit, line numbers aside, as the gate judges it.
- **What runs:** `scripts/` as the base commit has it (with a local kit, the kit's), on a copy of the working files. It is mounted
  read-only outside `/work`, so an agent that edits the script changes nothing here. What the script writes stays in the copy.
- **Slow or broken scripts:** a check is stopped after 10 seconds. After two that were stopped or could not run, or after 3
  minutes of checks together, the hook is off for that session. The build goes on.
- **No script, or the `external` agent:** the run says so once and goes on without it.

`result.tsv` has how often it ran, its seconds and how many problems it told, and the PR's details say the same. The box reports
these numbers, so nothing depends on them. The PR warns when the check was on and never ran. `local/hook/edit_check.py` does the
work, and each agent's file wires it in (`agent_hook`).

## What the PR says

The runner's facts come first, then the agent's words:

1. added code the ticket does not name (below);
2. warnings: red on base, what the guard let through, each `TP-NOTE` of the gate;
3. diffs of files a reviewer should read: test data, golden files, test setup, files that run commands on your machine when you open the branch
   (`.vscode/`, `.husky/`, `.envrc` and the like), and files that instruct coding agents;
4. the gate's result, and the hosts that were reached and refused;
5. the agent's summary and the end of the gate's log, as plain quoted text, so nothing in them can hide the rest, close an issue or mention anyone.

If the repo has a PR template, the body fills it in after the runner's facts, with no checkbox ticked.

**Not in the ticket?** `local/lib/unasked.py` lists added code that the ticket does not name, in Python, Go, JavaScript and TypeScript files that are not tests:

- code that starts a process, opens a connection or runs text as code, and web addresses the ticket does not have;
- new top-level names and methods that the ticket does not spell and no other code uses;
- code that runs when a file is loaded.

It goes by names and uses no model, so it is a list to look at, not a verdict, and an empty one proves nothing. Extra code inside a function the ticket asked for,
or code made to hide, gets past it.

## Records of a run

The run folder is `~/.cache/ticket-to-pr/runs/<run>/`:

| File | Holds |
|---|---|
| `gate.log`, `gate-1.log`, ... | the last gate run, and each attempt's |
| `result.tsv` | the outcome and its numbers, below |
| `cost.tsv` | one row per agent session: tokens, and dollars where the agent reports them |
| `egress/log.jsonl`, `egress/summary.txt` | every connection |
| `work/` | the clone with the change |

Useful rows in `result.tsv`: `result` (`fail:needs-human`, `fail:agent`, `fail:secret`, `fail:fence`...), `first_attempt` (what stopped the first one: `guard`, `gate`, `infra`,
`needs-human`, `agent`, or `pass`), `minutes`, `seconds`, `cost_usd`, `tokens_in`, `tokens_out`, `cost_sessions`, `model`, `models_used`, `review_model`, `kit` (the kit's
commit) and `image`.

Spend is the agent's own report: it is kept, never a limit. A plan's sessions count for the ticket it belongs to, marked `saved:`.
