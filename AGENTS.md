# ticket-to-pr: notes for agents

This repo is a kit: it turns a markdown ticket into a PR on *another* repo. Work out which job
you have before you read further.

## Job 1: install the kit in a repo

Follow [`INSTALL.md`](INSTALL.md) step by step; it is written for you. Open a PR on the target
repo and do not merge it. Never handle tokens: signing in (`claude setup-token`, `codex login`,
`ticket-to-pr login`, `gh secret set`, `security add-generic-password`) is the person's job, in their own terminal.

## Job 2: change the kit itself

### Claim it first

Sessions on several machines work here at once. Before you start on something run `scripts/claim/claim.sh 218` (an issue, `T-132`, or a
title in quotes); before the runner too: `scripts/claim/claim.sh T-132 && ticket-to-pr T-132`. Any exit but 0: do not start it.
Work on the branch it names and push after every commit; bring `main` in with a merge, and never amend, rebase or force-push
what is pushed. A push is refused: `scripts/claim/claim.sh --list`; if the claim id you were given is gone, the claim was
released: stop, do not pull. When the work is merged or given up, release it: `scripts/claim/claim.sh --release 218`. Release a claim that
is not yours only when it says MERGED or the repo's owner tells you to. All of it is public: no machine names, home paths or personal details.
An agent that the runner started, or that was asked on a PR, works on something already claimed: it skips this.

### Layout

| Path | What it is | Used by |
|---|---|---|
| `.github/workflows/ticket.yml`, `review.yml`, `fix.yml` | Reusable workflows: ticket to PR, Claude review, `@claude` fixes | repos on Actions, through `@v2` |
| `template/` | What `install.sh` copies into every repo: workflow stubs, skills, standards, ticket template | `install.sh` |
| `stacks/<stack>/check.sh` | The gate per stack (`go`, `python`, `node`), copied to the repo's `scripts/check.sh`; `stacks/make/` is the gate for a repo with a Makefile: its make targets, then the stack's audit. The Go and Python gates also run the repo's own `scripts/check-repo.sh` (`repo_check`), if it has one | `install.sh --stack`, `--make` |
| `skills/ticket-to-pr/SKILL.md` | The skill an agent in a person's terminal uses to start runs and report them; it never does the work | `get.sh --local` links it |
| `get.sh` | One-command install: fetches the kit to `~/.ticket-to-pr`; with `--local` on a Mac brews the runner's tools, makes its VM, then runs `install.sh` on the current folder | `curl ... \| bash` |
| `install.sh` | Install (`--local`, `--commit`, `--stack`), refresh (`--update`: kit files, and a gate still as an older kit wrote it), health check (`--update --check`), removal (`--uninstall`) | people and agents |
| `local/run.sh`, `local/live.sh` | The local runner (the Mac is the main runner) and tests that need keys; `local/vendor/rpi/` is HumanLayer's [rpi](https://github.com/humanlayer/skills) skill (MIT, pinned in `SOURCE`), which the agent plans with | people |
| `local/lib/box.sh`, `guard.sh`, `kit.sh`, `prbody.sh`, `doctor.sh` | The container and its settings; what a change may not do; the local kit (the repo's ignored `.ticket-to-pr/kit/`, copied into each clone, kept out of the commit); PR bodies poured into the repo's PR template; `ticket-to-pr doctor` | `run.sh` |
| `local/lib/plan.sh` | Planning: when a ticket gets a plan, where it waits (`.ticket-to-pr/plans/<id>/`, with its spend), the agent's file list kept to plain paths, the coworker's draft PR | `run.sh` |
| `local/lib/issue.sh` | `--issue <N>`: a GitHub issue as a ticket file, its text kept from passing for the ticket's fields; `status: ready` only when its author can write to the repo | `run.sh` |
| `local/lib/review.sh` | The cross-model review (`TP_REVIEW_AGENT`, off by default): another plug-in and model reads the guarded tree after the gate in a box of its own (its API only, its own sign-in), writes findings as JSON; a high, high finding stops the ticket (`TP_REVIEW_BLOCK`) after its fix rounds (`TP_REVIEW_FIX`: the blocking findings, structured, back to the builder; a fence on the files no blocking finding names, `TP_REVIEW_FENCE`: named to the re-check and in the PR, or a stop; the full gate; a re-check of each finding); the rest go in the PR. `eval/review/`: ten fixed changes, five with a planted problem, to measure a reviewer | `run.sh` |
| `local/lib/skills.py`, `tests/skills.py`, `tests/agents-live.sh`, `.github/workflows/agents.yml` | The list of the repo's own skills that an agent does not show itself; the live half runs every agent in the box against a stand-in model (needs docker and the image) | `run.sh`, `ticket.yml` (fetched at `kit-ref`), `lint.yml`, `agents.yml`, you |
| `local/lib/config.sh`, `template/.ticket-to-pr/config` | Settings resolved in one place: flag, shell, the repo's `.ticket-to-pr/config`, `~/.config/ticket-to-pr/config`, default; each run prints the choice and its source. A new setting is one line in `CONFIG`; a ticket's `size:` (easy, medium, hard) picks `TP_PLAN` (a ticket's own `plan:` line wins), `TP_GATE_RETRIES`, `TP_REVIEW`, `TP_REVIEW_FIX` and `TP_REPRO` (`<KEY>_HARD` and the like); `TP_BOX_MEMORY` replaces the old `.ticket-to-pr/memory` file (still read, with a note, when no layer sets it). Every setting is in one table, local/README.md's Settings. The files take only settings that cannot loosen the box; `install.sh` writes both commented out and never replaces them | `run.sh`, `live.sh`, `install.sh` |
| `local/lib/repro.sh` | Reproduce first (`TP_REPRO`, by size, off by default): a session writes tests from the ticket alone, in new test files, before the build; red on base must see them fail; the building agent must make them pass; after the gate the runner runs them as written on the change (`repro_verify`; a failure is a failed gate); dropped when they pass on base or the session touched anything else | `run.sh` |
| `local/lib/gomod.sh` | Private Go modules: the Mac downloads what the default branch's `go.mod` needs and the container loads it into its cache; no credential enters the container | `run.sh` |
| `local/lib/complexity.py` | Complexity of the Go and Python files a change touched, before and after, for the PR body | `run.sh`, `ticket.yml` |
| `local/lib/unasked.py`, `tests/unasked.py` | Added code the ticket does not name, for the top of the PR: a check by name, with no model; it reads git's objects and runs nothing of the change. Never a refusal, and it always says what it did not read | `run.sh`, `ticket.yml` (fetched at `kit-ref`), `lint.yml`, you |
| `local/agents/<name>.sh` | One file per agent; the contract is in [`local/agents/README.md`](local/agents/README.md) | `run.sh --agent` |
| `local/Dockerfile` | The container image. A change bumps the tag in `local/lib/box.sh` (every Mac then builds it on its next run); before merge, run `ticket-to-pr --gate-only` with the new image in each repo that uses the runner and list the results in the PR | `run.sh` |
| `tests/local.sh`, `tests/install.sh` | Offline tests of the runner's functions, of install.sh's gate choice and of the Actions guard step | `lint.yml`, you |
| `tests/stacks.sh`, `.github/workflows/stacks.yml` | Each stack's gate on throwaway repos; `--live` runs the real tools against planted faults (`STACKS_WHERE=host`: on this machine, not in the container), and CI does on a PR that changes a gate | `lint.yml`, `stacks.yml`, you |
| `tests/gates.sh` | The guard's refusals and warnings and red on base, on throwaway repos (`--live`: red on base in the container) | `lint.yml`, you |
| `local/lib/prove.sh`, `local/lib/prove.py`, `tests/prove.sh` | `--gate-only --prove`: one failing test per language, planted beside the repo's own, in one more run of its gate each; caught only when the test ran and the gate failed | `run.sh`, `lint.yml`, you |
| `tests/complexity.py` | Each shell function holds at most 25 decision points (cyclomatic complexity: `if`, `elif`, loops, `case` branches, `&&`, `||`); a script's top level is not held to it. Split a function that goes over by responsibility. The Lint workflow holds Python to the same 25 with ruff (C901) | `tests/run-minors.sh`, you |
| `local/egress/egress.py`, `local/lib/egress.sh`, `tests/egress.py`, `tests/egress-live.sh` | The network lock: the allowlist proxy, its per-phase lists and log; offline host-rule tests; live escape tests | `run.sh`, `ticket.yml`'s agent job (fetched at `kit-ref`), `lint.yml`, you |
| `local/lib/relay.sh`, `local/egress/relay.py`, `tests/relay.py` | The login relay (`TP_LOGIN_RELAY`, on): one container per agent session that puts the real sign-in on the listed model calls; the box gets a placeholder and no route to that API. An agent joins with `AGENT_RELAY` in its file (`claude` and `codex` so far) | `run.sh`, `review.sh`, you |
| `local/lib/redbase.sh`, `local/lib/redcases.py` | Red on base: the change's tests must fail on the base commit, and one that did must pass with the change, matched by name from each runner's own report. This repo's `.ticket-to-pr/test-cmd` runs its shell suites for it | `run.sh` |
| `local/lib/memory.sh`, `tests/memory.sh` | Lessons from earlier runs on a repo (`TP_MEMORY=on`, off by default): the runner records the checks the guard or gate failed on, in plain fields on the Mac, checks each against the base commit before a ticket, and shows the best five in `.ticket-lessons.md`; the guard and gate never read them | `run.sh`, `eval/hard/run.sh` |
| `local/lib/publish.sh`, `tests/publish.sh` | Publication: one publisher per ticket on this machine (locks, with python3), the claim written before the push, and the recovery of an interrupted one | `run.sh` |
| `local/lib/room.py`, `tests/room.py` | The wait for room in the VM before a box starts (`TP_BOX_WAIT`, on) | `box.sh` |
| `local/lib/bestof.sh`, `local/lib/bestof.py`, `tests/bestof.py` | Best of N (`TP_BEST_OF`, off by default): N whole runs of `run.sh --no-pr` at once in one run folder (`attempt-<k>/`); the picker ranks them by what the runner checked (DONE, red on base, agreement by patch id, the cross-model review's findings when it ran, guard warnings, size, number), merges their spend, and only the pick is pushed | `run.sh`, `eval/hard/run.sh` |
| `local/lib/revise.sh` | `--revise`: a person's comments and the failed Actions jobs on a ticket's open PR to the agent, in `ticket_plan`'s place; the build, checks and publishing are the first build's, over the whole PR; the reply marks when the comments were read. `--revise-all` (cron): the same for each open ticket PR with something new, at most `REVISE_MAX` rounds each, kept in `$TP_HOME/revise/` | `run.sh` |
| `local/lib/status.sh` | How a ticket ends and `ticket-to-pr status`: every end goes through `ticket_end <state> <message> [<PR url>]`, which prints the result line and writes the run's record (`status.tsv`); `status` reads those records, never the printed text | `run.sh` |
| `local/lib/spend.sh` | Model spend per run: each agent session's tokens and dollars where the CLI reports them, in `cost.tsv`, `result.tsv` and the PR's details (a reviewed plan's sessions included, marked `saved:`); why a session has none; tracked, never limited | `run.sh`, `eval/score.sh` |
| `scripts/claim/claim.sh`, `scripts/claim/test.sh` | Claims a piece of work on this repo (above), and its offline test; not part of the kit: `install.sh` copies nothing from `scripts/`. swiftwren has the same two files: change both | people and agents who change the kit |
| `eval/` | Factory against a bare agent on tasks mined from a repo's history, scored on the commit's hidden tests; `eval/facts_replay.py` replays a repo's history to see whether remembered repo facts would name the files a ticket changes (no agent) | you |
| `docs/` | Dated records, not guides: the readiness review, the rollout plan (steps 1 and 2 done, the rest on hold), the eval budget; `docs/demo/` makes the README's GIF | you |
| `examples/<name>/`, `tests/examples.sh` | Tiny example repos, one per shape the kit must handle, each with an `expect` file; the test installs the kit into a copy of each, checks `expect`, runs the gate (`--box`: in the runner's container) | `lint.yml`, you |

### Rules

- Repos call the workflows at `@v2`; `v1` is frozen. A change reaches every repo when the `v2`
  tag moves, so nothing moves `v2` without the proof below.
- There is one guard: `local/lib/guard.sh`. The local runner sources it; the gate job of
  `.github/workflows/ticket.yml` fetches it at `kit-ref` and runs the same `guard` and
  `guard_warnings`, and `tests/install.sh` runs that step on refusal cases; a change to it reaches
  Actions when `v2` moves. It refuses protected
  paths, `.gitattributes`, `.gitmodules`, symlinks and gitlinks, a dropped executable bit (`100755` to
  `100644`; the local runner puts the bit back first, `keep_exec`), and folders git takes for a bare
  repository (`HEAD`, `refs`, `objects` in any case, no `.git`); new compiled Python files (`__pycache__`,
  `.pyc`; the clone's exclude list keeps out those the tests leave, `no_compiled`); a test file or code in a test folder
  deleted, or a Go, Python or JS test taken out of a file it keeps (unless moved to another changed
  test file by name, or renamed: 80% of its body in a new test); unconditional skips and focused
  tests (also by a module alias: `@ut.skip`; Go's `b.Skip` and a suite's `T().Skip`, JS's `.skip.each`); runner settings and pytest hooks or plugins that drop or
  relabel tests, and the Vitest or Jest settings that choose test files (`include`, `exclude`, `roots`,
  `testMatch`... in a vite, vitest or jest config or package.json); `importorskip`
  outside a new test file; build constraints on existing Go tests; an existing test made to return
  first; an existing JS test put under more conditions than it had (`if`, `else`, `switch`, `while`,
  `do`, a `for` or `describe.each`/`.for` not over a literal array, `?`, `&&`, a
  `describe.skipIf`/`runIf` or a `{ skip }` option, or a call through another name than
  `it`/`test`/`describe`, around it; headers over several lines and Allman braces count; a condition
  edited in place does not) or given a `ctx.skip()`/`this.skip()`/`t.skip()`; a test function bound
  in a test file to what may be a no-op (`const it = c ? global.it : () => {}`, `skip as it`) or
  assigned on `global`/`globalThis`; a TestMain that no longer runs the tests or exits 0 after `m.Run()`; a formatter or linter
  ignore added for a file the change edits. `guard_warnings` names the rest for the PR:
  conditional skips in new tests or blocks, moved, renamed or changed test lines, TestMain, conftest and other
  test setup, test helpers, changed expected output (golden, snapshot, test data), formatter and
  linter settings (`.prettierignore`, `[tool.ruff]` and the like), lockfiles, dev-tool files that run
  commands on a reviewer's machine, coding-agent settings and instructions (`.mcp.json`, a nested
  `AGENTS.md`, `CLAUDE.md`, `.claude/` or `.agents/`, `.cursor/`, `opencode.json`, `.gemini/`, `.codex/`, `.pi/`, `.deepagents/`, `.zed/`; a
  top-level `.claude/`, `.agents/`, `AGENTS.md` or `CLAUDE.md` stays refused), Go code outside the tests that imports `testing` or sets a `test.` flag; the files
  a reviewer should read go to `TP_GUARD_SHOW` and their diffs onto the PR. A refusal is not final
  locally: the agent gets one retry with the guard's reasons in `.ticket-gate.log`, as for a gate failure.
- An agent never gets a GitHub token or a key: on Actions the agent and gate jobs have none and
  only `publish` holds a token: a GitHub App's, minted per run for that repo alone (contents, pull
  requests, statuses) and revoked when the job ends; `TICKET_BOT_TOKEN` only where no app is set.
  Locally the container holds only the agent's own sign-in; `claude`'s and `codex`'s not even that (the login relay, `local/lib/relay.sh`).
  On Actions the agent runs as `tp-agent` behind the egress proxy; every agent step starts it through `tp-as-agent`.
  It works in a copy of the checkout of its own; the job's other steps take the change only as what `tp-as-agent` prints.
  Keep it that way.
- The reusable workflows pin every action by commit, its version beside it: move both together, after reading what
  changed. A stub passes a reusable workflow only the secrets it names. `fix.yml` uses no cache.
- The workflows in `template/.github/workflows/` run a ticket's code only on a PR that is ready for
  review: every `pull_request` job checks `github.event.pull_request.draft == false`, and no `push`
  trigger takes `ticket/**`. `doctor.sh`'s `push_warnings` names a repo's workflows that do otherwise
  (`doctor`, `--gate-only`); `tests/install.sh` checks the templates pass it.
- Keep the kit small. Before adding a feature, check whether the agent, the repo's own gate or
  GitHub already does it.
- The review rules live in `template/AGENTS-ticket-section.md` (Code Review Rules; Copilot, Codex
  and Claude all read them from a repo's AGENTS.md). `review.yml` keeps a fallback copy for repos
  with an older block: change both together.
- Docs change in the same PR as the behaviour: `README.md`, `INSTALL.md`, `local/README.md`,
  `local/agents/README.md`, `template/backlog/README.md`, `install.sh`'s printed next steps.

### Check a change

```bash
make check               # bash -n, shellcheck and every offline test (no docker, no agent): the Makefile lists them
actionlint .github/workflows/*.yml template/.github/workflows/*.yml
bash tests/egress-live.sh                      # the network lock, live: needs docker and the image
STACKS_WHERE=host bash tests/stacks.sh --live  # the gates against planted faults, about 6 minutes: after a change to stacks/ (needs go, golangci-lint, node and uv)
bash tests/examples.sh   # each example: install, expect, gate (needs go and uv; --no-gate skips the gate)
```

CI runs the same (`lint.yml`), on Linux and on a Mac; `stacks.yml` runs the gates against planted faults on a PR that changes them. A new offline test goes in the Makefile, which the Linux job runs (`make check`), and in `lint.yml`'s macos job.

The scripts run with a Mac's bash 3.2 and BSD tools: no `case ... in x)` inside `$( )` (write `(x)` or use a function), no
`awk -v RS='\0'`, no GNU-only options.

A change that touches how the kit reads a repo (install, the gate, the runner's checks) gets an
example when none has that shape yet: `examples/<name>/` with the repo's files, a README naming
the shape, and an `expect` file (keys in `tests/examples.sh`). Keep examples tiny and free of
third-party dependencies, so the gate's audit does not go stale. Then prove it on a sandbox before release:

- Local runner: `local/run.sh --agent <agent> --no-pr <sandbox clone> <ticket.md>`, on
  `ljammula/ticket-to-pr-sandbox` (Go) and `ljammula/ticket-to-pr-sandbox-py` (Python).
- Actions: push your kit branch; on a sandbox trial branch, point the stub at it
  (`ticket.yml@<branch>` and `kit-ref: <branch>`), add a `status: ready` ticket, then
  `gh workflow run ticket.yml --ref <trial branch> -f ticket=... -f agent=...`. Close the trial
  PRs and delete the trial branch afterwards.

### Release

Merge the PR (squash), then `git tag -f v2 && git push -f origin v2`. Repos whose stub lacks a new
input need it added by hand; `install.sh --update --check <repo>` tells you which.

A gate change reaches repos already onboarded through `update`: `install.sh` recognises an unedited gate
from an older kit by its content, against every version of `stacks/<stack>/check.sh` in the kit's git
history (a make gate rendered with the targets it records), and replaces it; an edited gate is only
reported. So never rewrite a released `stacks/*/check.sh` commit, and keep the kit a full clone (get.sh's).

## Writing

Commits: `<emoji> [type] scope: subject` plus short bullets (✨ feat, 🐛 fix, 📝 docs, 🔧 chore,
♻️ refactor). Plain words, short sentences.
