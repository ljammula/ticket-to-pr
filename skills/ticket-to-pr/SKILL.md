---
name: ticket-to-pr
description: Run markdown tickets through the ticket-to-pr runner, which plans and builds each one in a keyless container, gates it and opens a PR. Use only when the user asks for ticket-to-pr by name, for example "run T-003 with ticket-to-pr", "ticket-to-pr these two tickets" or "what is waiting in ticket-to-pr". For any other coding request, work as usual and do not use this skill.
---

# ticket-to-pr

You start runs and report how they ended. The runner's own agent does the work in a container, and the runner checks it
and opens the PR. All commands and options: `ticket-to-pr --help`.

## Never

- Edit, build or test the ticket's code, the run's clone (`~/.cache/ticket-to-pr/runs/...`) or a PR the runner opened.
  If the user wants you to do the work yourself, they say so, and you stop using ticket-to-pr for that ticket.
- Run `--approve`, `--revise`, `--revise-all` or `--learn`, add the `plan-approved` label, or rerun a changed ticket, unless the
  user asked for it in this conversation.
- Install or update the kit, or change `.ticket-to-pr/` settings, without the user's yes.
- Handle a token. Signing in is the user's job, in their own terminal.

## Run a ticket

1. **Check.** In the repo's root run `ticket-to-pr doctor` (with `--agent <name>` if the user named one).
   - ❌: show the line and its fix, and stop. ⚠️: go on.
   - It names your sandbox, or docker or the network is refused: ask the user to approve running ticket-to-pr outside the sandbox.
   - No such command: use `~/.local/bin/ticket-to-pr` if it is there. Else offer this setup, do not run it unasked:
     `curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local`
2. **Find the ticket.** One of:
   - an id (`T-003` finds `backlog/T-003-*.md`) or a file, with `status: ready`;
   - a GitHub issue: `ticket-to-pr --issue <number>`. If it stops because the author cannot write to the repo, show the
     user the file. Only they set `status: ready`;
   - the user's description: write the ticket from `.ticket-to-pr/kit/backlog/TEMPLATE.md` (or `backlog/TEMPLATE.md`), show
     it, and run it once they agree.
3. **Start it:** `ticket-to-pr [--agent claude|codex|copilot|opencode|pi] [--model <name>] <ticket>...`
   - Leave out the agent and model unless the user named them. Never pick `external`.
   - Other settings go before the command (`TP_REVIEW_AGENT=codex ticket-to-pr T-003`), only when the user asks.
     The list: `~/.ticket-to-pr/docs/settings.md`.
   - It takes 3 to 20 minutes a ticket, more for hard ones. Run it in the background if you can and wait for it to end.
     Otherwise give it a timeout of at least 30 minutes a ticket. `ticket-to-pr status` shows a live run and its log.
4. **Report.** Read the last lines of the output and give one line per ticket, then what the user can do.

## What each ending means

| Line starts with | Tell the user |
|---|---|
| `DONE` | The PR link. It is a draft unless the line says `(ready for review)`: they read it, then `gh pr ready <n>` and merge. Never do that for them. With `--no-pr`, the folder that holds the commit. |
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | The plan, in the chat: [Show a plan](#show-a-plan). |
| `PLANNED`, `PLAN UNCHANGED`, or another `PLAN` line with a PR link | The link: a draft PR holds the plan. Comments there revise it on the next run; the `plan-approved` label builds it. |
| `ALREADY BUILT` | The link to the ticket's open PR. Nothing new was built. They can revise, merge or close it. |
| `ANSWERED` | The agent answered their comments on the PR, with no commit. |
| `NO COMMENTS` | `--revise` found no new comment or failed check on the PR. |
| `NO CHANGE` | No PR. Show the summary under the line: it may answer a question. |
| `NEEDS HUMAN` | No new PR (with `--revise`, the PR is as it was). Show the reason under the line and ask whether to change the ticket and rerun. If it says `Recovered <PR link>`, give the link: they compare the saved plan with that PR before any other build. |
| `NOT DONE` | The reason and the run folder. For a failed gate, show the end of `gate.log` there. If it names `doctor` or the base gate, the ticket is not the problem: show that fix. Else ask whether to change the ticket and rerun. |
| `INTERRUPTED` | The run was stopped. Ask whether to run it again. |
| `BASE GATE FAILED` | No ticket ran: the repo's checks already fail on the default branch. Show the end of the log it names. Only if this ticket is the fix for that, offer `--no-base-gate`. |
| `error:`, and no ticket line | No ticket ran. Show the line: it names the fix. |

Exit status: 0 when every ticket ended `DONE`, `ANSWERED`, `ALREADY BUILT` or with a plan waiting; else not 0. Minutes, cost and
review findings are in `result.tsv` in the run folder.

## Show a plan

The plan is in `.ticket-to-pr/plans/<id>/`. Show it in at most 25 lines; don't only name the folder:

1. why it waits (on the `PLAN READY` line);
2. the approach, in 2 or 3 lines, from `summary.md`, or the design discussion (`04-*`) if there is none;
3. each item under `## Design Questions`: the question, its options, and the one the plan picked;
4. the `## Phase` headings of the outline (`05-*`), one line each;
5. "Edit the files in `<folder>` if you want, then say build."

Then do what they answer. Keep the options the run started with (`--agent`, `--model`, `--no-pr`):

| They say | You do |
|---|---|
| "go", "build it" | `ticket-to-pr --approve <ticket>` |
| "Q1 B, then build" | Write their words to `feedback.md` in the plan's folder, then `ticket-to-pr --approve <ticket>` |
| "revise it: ..." | Write their words to `feedback.md`, then `ticket-to-pr <ticket>`. Show the new plan the same way. |
| "let a coworker review it" | `ticket-to-pr --plan-pr <ticket>` |

Write their words as they said them, with the question they answer. Do not edit the plan's other files.

## Change a PR

They comment on the PR and say "revise it": `ticket-to-pr --revise <ticket>`. It updates the same PR. If they tell you the
changes instead, offer to post their exact words as a comment on the PR first.

## What needs me?

`ticket-to-pr status` lists, for every repo on this machine, what is running and what waits for the user. It starts nothing.
