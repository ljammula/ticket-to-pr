# ticket-to-pr

Write a ticket in markdown. An agent plans it, builds it and opens a draft PR. You review and merge.

```text
 you, or your agent's terminal         your Mac: the runner
+----------------------------+      +------------------------------------+
| ticket-to-pr T-001         | ---> | fresh clone, then plan (waits)     |
| PLAN READY: read it, then  | <--- |   v                                |
| ticket-to-pr --approve     | ---> | container: the agent               |
|                            |      |   no keys; sign-in kept outside*   |
| (Claude, Codex or Copilot  |      |   v                                |
|  can run this for you)     |      | guard --> gate (no keys, 1 retry)  |
| DONE: PR link              | <--- | push + PR --------------> GitHub PR --> you review
+----------------------------+      +------------------------------------+
* Claude and Codex. Copilot's own sign-in is in its box.
```

![A real run on a sample Go repo, 20x faster: the plan waits for you, then --approve builds it and the gate passes](docs/demo/demo.gif)

| | |
|---|---|
| **Agents** | Claude Code, Codex, GitHub Copilot, on your own subscription |
| **Stacks** | Go, Python, Node |
| **Runs on** | your Mac (the agent cannot reach your keys) or GitHub Actions |
| **Safety** | a ticket's code PR opens only after the repo's gate passes; nothing merges without you |

## Install

From the repo you want to use it in:

```bash
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
gh auth login        # runs that open PRs need it
```

- Leave out `--local` for GitHub Actions. `--local --commit` puts the kit in the repo to share.
- **Mac:** installs what is missing (colima, docker, docker-compose, jq, gh). Details: [Set up](local/README.md#set-up).
- **Linux:** installs nothing. Bring your own docker, git 2.43 or later, python3, jq, gh: [On Linux](local/README.md#on-linux).

Then:

1. Make `scripts/check.sh` the repo's real check.
2. Run `ticket-to-pr --gate-only` until it prints `GATE PASSED`.
3. Run `ticket-to-pr doctor`.

Steps and options: [INSTALL.md](INSTALL.md). Or hand it to your coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

## Sign in an agent (once per Mac)

| Agent | Sign in |
|---|---|
| Claude | `claude setup-token`, then `security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w` |
| Codex | `codex login` |
| Copilot | A fine-grained token with only **Copilot Requests**, saved as `COPILOT_GITHUB_TOKEN` the same way ([steps](local/agents/copilot.sh)). On a Mac where tokens are not allowed: [a GitHub App](local/README.md#copilot-through-a-github-app), then `ticket-to-pr login --agent copilot <client id>`. |

**Linux** has no keychain: put `export CLAUDE_CODE_OAUTH_TOKEN=<token>` (or `COPILOT_GITHUB_TOKEN`) in
`~/.config/ticket-to-pr.env`, `chmod 600` it, and source it from `~/.bashrc`. `ticket-to-pr doctor` prints these steps.

## Run a ticket

1. Copy `.ticket-to-pr/kit/backlog/TEMPLATE.md` (committed kit: `backlog/TEMPLATE.md`) to
   `backlog/T-001-short-name.md`. Fill it in and set `status: ready`. Or start from a GitHub issue, on the Mac:
   `ticket-to-pr --issue 42` ([how](local/README.md#run-tickets)).
2. Run it:
   - **Mac:** `ticket-to-pr T-001`
   - **Actions:** **Actions > Ticket to PR > Run workflow**, or
     `gh workflow run ticket.yml -f ticket=backlog/T-001-short-name.md -f agent=claude`
3. Read the draft PR. Want something changed? Comment on it, then `ticket-to-pr --revise T-001` (Mac): the agent
   works your comments and any failed checks, and updates the same PR. `--revise-all` does it for every PR that waits, from cron
   if you like ([how](local/README.md#revise-every-waiting-pr)). Then mark it ready (`gh pr ready <n>`) and merge.

> **Drafts still run your CI.** Make jobs that hold secrets or run the change's code skip drafts, and limit
> `on: push` to `main`: [CI and drafts](local/README.md#ci-and-drafts). `ticket-to-pr doctor` names jobs that don't.

| Option | Default |
|---|---|
| `--agent claude\|codex\|copilot\|opencode\|pi\|external` | `claude` (or `TP_AGENT`). `opencode`, `pi`: a model you serve yourself. `external`: any agent outside the box. |
| `--model <name>` | the agent's own (Actions: the **model** field) |
| `--no-pr` | off: stop after the commit |
| `TP_PR_READY=1` | off: open PRs ready, not draft. Only for a repo whose CI holds no secrets. |
| `TP_BEST_OF=3` | off: build the ticket 3 times at once (2 to 5) and push the one the gate and tests pick, the reviewer's findings breaking ties when one runs ([Best of N](local/README.md#best-of-n)). About 3x the tokens. |
| `TP_REVIEW_AGENT=codex` | off: a second agent reviews each change after the gate. **Read first** points to up to three places to check in the draft. A sure, serious finding stops it after fix rounds by the ticket's size ([Cross-model review](local/README.md#cross-model-review)). |
| `TP_TESTS_FIRST_HARD=on` | off: for `size: hard` tickets, a session writes tests from the ticket alone before the build, and the build must pass them as written ([Reproduce first](local/README.md#reproduce-first)). One more session a ticket. |

Every option, setting and output: [Run tickets](local/README.md#run-tickets). Old runs: `ticket-to-pr clean`.

### Keep lessons from reviews

When a correction should apply to future tickets, merge it into a rules file. Builders and reviewers get
every `.agents/rules/<topic>.md`, one file per topic, and a root `rules.md` if the repo has one. Only reviewers get the
root `REVIEW.md`. The local runner reads them from the base commit. The guard stops tickets from changing any of them. GitHub Actions loads them for tickets
and reviews, not for `@claude` fixes.

The runner takes at most 8,000 bytes of the rules together and 8,000 of `REVIEW.md`, ending on a whole line, and warns in the terminal and PR
if it cuts anything. A link, another non-file or unreadable text stops the ticket before an agent starts.
These [shared rules](local/README.md#lessons-from-reviews) are separate from `TP_MEMORY`'s record of failed
checks on one machine and the next steps in a plan folder's `REVIEW.md`.

Run `ticket-to-pr --learn` to open a draft PR with up to three new rules and two removals. In a repo with the kit's Go or
Python gate it may open a second one, with a [check that catches the mistake](local/README.md#a-check-in-place-of-a-rule)
in place of a rule.
If a rules PR is already open, the command prints its link and stops before reading the history.
The runner checks for new merges since the mark in the most recently created closed or merged
rules PR. With none, it stops before reading PR details. Otherwise it rereads the 300 newest merges,
excluding rules PRs, at about the cost of `--full`. It reports any new merges beyond that limit.
The first run and `--full` count all selected PRs as new. Neither session starts without eligible
text from at least one new PR. A rule must address the same mistake in two different PRs, including
at least one new PR. The runner cites the PR that merged last and links every source with its
quote in the draft. A missing or invalid mark falls
back to the rules PR's creation time.

Use `ticket-to-pr --learn --full` to revisit the last 300 merges for late comments or lessons
that missed the cut. Add `--no-pr` to preview. Both modes remember rules you turned down in the
20 newest closed or merged rules PRs. That includes rules you removed. A paraphrase can slip through.
Closing a draft or putting a line back protects that line from another removal proposal.

The runner reads comments and reviews by people with write access, including on ticket PRs, and descriptions
of faults found or fixed on other PRs. Comments and descriptions an agent writes from a person's
account count as that person's. Bots, runner replies and PRs adding lines to either rules file are
excluded. Comments and descriptions each get 100,000 characters in all, descriptions at most 2,000 per PR.

A removal needs a tracked check that catches the mistake, a name from the rule that has
disappeared from the code, or another rule that covers it. A fresh session challenges each proposal.
Without a clear vote to remove, the rule stays. Even at 20 rules the runner can propose a swap.
It fits additions after confirmed removals, up to 20 rules total and 8,000 bytes per file.
The [local command](local/README.md#propose-rules-from-merged-prs) requires the network lock.
It prints the evidence and saves `rules.patch` and `pr.md` before pushing. Only rule files change,
so no gate runs. Read the draft and delete unwanted additions. To keep a rule, put its line back
before merging. If opening the PR fails after the push, use the printed branch name and saved
body to open it yourself.

Use `ticket-to-pr --learn --no-pr` to print and save proposals without checking for an open rules PR
or writing to GitHub. Both modes leave your checkout unchanged.

### See what needs you

`ticket-to-pr status`, from any folder, lists every ticket on this machine, over all repos, that is running (with the
log to follow) or waits for you: a plan to read, a draft PR and whether its CI failed, a question the agent stopped
on, a failed or killed run. Use `ticket-to-pr history` for JSON Lines, including failed starts and pruned records.
[Retrying a ticket](local/README.md#retry-after-an-interruption) checks for an existing draft or interrupted push.
Set `TP_RED_ON_BASE=block` to stop bug and feature builds when the [test evidence](local/README.md#red-on-base) is inconclusive.

### Review a plan

Medium and hard tickets are planned first, on the Mac only; easy ones skip the plan by default. `plan: skip` in the ticket: no plan. `plan: auto`: no wait unless it touches a risky path. A ticket with no `plan:` line follows the repo's `TP_PLAN` in `.ticket-to-pr/config` (by default skip for easy tickets and review for medium and hard; per size too, such as `TP_PLAN_EASY=review`).

```text
 ticket-to-pr <id>
        |
        v
 PLAN READY  <--------------------------------+
   plan in .ticket-to-pr/plans/<id>/          |  PLAN REVISED
        |                                     |  (agent rewrote it)
        +-- optional: write feedback.md,      |
        |   run ticket-to-pr <id> ------------+
        |
        |  1. edit the plan files
        |  2. ticket-to-pr --approve <id>
        v
 BUILDING  agent, guard, gate
        |
        v
 DONE  draft PR: review, mark ready, merge
```

| State (the run's last line) | Do |
|---|---|
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | Edit the plan files, then `ticket-to-pr --approve <id>`. |
| `PLANNED` (plan in a draft PR, via `--plan-pr`) | Add the `plan-approved` label, then `ticket-to-pr <id>`. |
| `DONE` | Review the draft PR. Changes: comment on it, then `ticket-to-pr --revise <id>`. Else mark it ready, merge. |
| `ALREADY BUILT` | The ticket has an open PR, which the line links. Review it, or `ticket-to-pr --revise <id>`. |
| `NO CHANGE`, `NEEDS HUMAN` | No PR: the agent changed nothing. Read its answer or question, printed below the line. |
| `NOT DONE` | Read the reason and the run folder it names. Fix the ticket, rerun. |

Each waiting plan's folder has a `REVIEW.md` with these steps. The folder is gitignored: a PR carries code, never
a plan. Details: [Plan before code](local/README.md#plan-before-code).

### From your agent's terminal

Say "run T-003 with ticket-to-pr" to Claude Code, Codex or Copilot. The agent starts the run and reports the PR
or the failure. A waiting plan comes to you in the chat; answer "go", "Q1 B, then build" or "revise: ...".

- The agent never does the ticket's work itself, and approves a plan only when you say so.
- `get.sh --local` links the skill into `~/.claude/skills`, `~/.codex/skills` and `~/.copilot/skills`:
  [SKILL.md](skills/ticket-to-pr/SKILL.md).
- Codex's default sandbox blocks the runner: run ticket-to-pr outside it (`doctor` says so).

## What the agent can reach

```text
 agent box ---+                         +--> package registries
 (no keys)    +--> egress proxy (logs) -+--> .ticket-to-pr/allow-hosts
 gate box  ---+                         +--> the agent's model API  (agent box only)
 (no sign-in)            everything else: refused
```

- **Your Claude or Codex sign-in stays out of the box:** a [login relay](local/README.md#the-login-relay) adds it to the model calls outside.
  Copilot still gets its sign-in in its box.
- Every connection is logged; the PR sums it up. A host on your machine or network only from your own
  `$TP_HOME/allow-hosts`.
- **Red on base:** after the gate, the change's tests must fail on the base commit, and one that did must pass with the change, matched by name; if not, the PR
  carries a warning ([what counts](local/README.md#red-on-base)).
- **Services:** `.ticket-to-pr/compose.yml` can start what tests need (a database), locked in like the boxes:
  [rules](local/README.md#services).
- **Prove it** on your machine: `bash ~/.ticket-to-pr/tests/egress-live.sh`. The last line must start `0 failed`.

Details: [What the agent can reach](local/README.md#what-the-agent-can-reach).

**Worth it on your repos?** `eval/` mines tasks from a repo's history and scores the runner against a bare agent
on hidden tests: [eval/README.md](eval/README.md). Five hard multi-file tickets with their results so far (best of N,
reproduce first: 4 of 5 on Dec 19, starlette still missed) are in [eval/hard/README.md](eval/hard/README.md); two
reviewers on ten planted and clean changes, and on four real misses, in [eval/review/](eval/review/README.md). On 35 fresh tasks (Dec 24) the runner passed 34 and
the bare agent 35, too close to call: [eval/fresh/](eval/fresh/README.md). Six small tickets with a local Qwen4
against Haiku 5.5 (Dec 20: 6 of 6 against 5 of 6), in [eval/medium/README.md](eval/medium/README.md).

## Limits

- The agent's PR can be wrong. The gate and the review catch a lot, not everything: you are the last check.
- Planning runs on the Mac only.
- **Flaky Go tests:** a test that fails, then passes on rerun, passes the gate (`FLAKY`) only if the change did not
  touch its test file and it also fails on the base; otherwise the gate fails. A test listed in
  `.ticket-to-pr/flaky-tests` is skipped (`QUARANTINED`), even when it would have caught a regression. Rules:
  [INSTALL.md step 3](INSTALL.md#3-prove-the-gate-passes).
- **Tested on:** a Mac Studio under Colima (ticket runs with the network lock, 12-17 and 12-18) and Linux (native
  Docker 29, bash 5 and 3.2). Under Docker Desktop, run `egress-live.sh` first. The Node gate was last tested on a
  Mac before the network lock.
- **Copilot Free** has no model picker: leave `--model` empty. Paid Copilot plans are untested.
- **Org allows only its own actions:** fork this repo into the org and point the workflows at the fork.

More: [INSTALL.md](INSTALL.md) (setup, reviewer, doctor, update, uninstall), [local/README.md](local/README.md)
(the Mac runner), [AGENTS.md](AGENTS.md) (changing the kit itself).

## License

[Apache-2.0](LICENSE). The rpi skill in `local/vendor/rpi/` is HumanLayer's, under its own [MIT license](local/vendor/rpi/LICENSE).

## Something wrong?

[How to open an issue](CONTRIBUTING.md), and have ticket-to-pr fix it.
