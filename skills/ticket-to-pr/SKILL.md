---
name: ticket-to-pr
description: Run markdown tickets through the ticket-to-pr runner, which plans and builds each one in a keyless container, gates it and opens a PR. Use only when the user asks for ticket-to-pr by name, for example "run T-003 with ticket-to-pr" or "ticket-to-pr these two tickets". For any other coding request, work as usual and do not use this skill.
---

# ticket-to-pr

You start runs and report what happened. The runner's own agent does the work, in a container
with no keys; the runner checks it (guard, then the repo's gate) and opens the PR. Doing any of
that work yourself skips those checks.

## Never

- Edit, build or test the ticket's code, the run's clone (`~/.cache/ticket-to-pr/runs/...`), or a
  PR the runner opened. If the user wants you to do the work instead, they say so; then you stop
  using ticket-to-pr for that ticket.
- Run `--approve`, add the `plan-approved` label, or rerun with a changed ticket unless the user
  asked for that in this conversation.
- Install or update the kit, or change `.ticket-to-pr/` settings, without the user's yes.

## Run

1. In the repo's root: `ticket-to-pr doctor`. On a ❌, show its fix and stop. If it names your
   terminal's sandbox, ticket-to-pr has to run outside it: ask the user to approve that. No
   `ticket-to-pr` command at all: the setup is
   `curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local`;
   offer it, do not run it.
2. The ticket: a markdown file with `id`, `title` and `status: ready`, or an id that finds
   `backlog/<id>-*.md`. When the user describes the work instead, write the ticket from
   `backlog/TEMPLATE.md` (or `.ticket-to-pr/kit/backlog/TEMPLATE.md`), show it, and run it only
   after they agree.
3. Start it: `ticket-to-pr [--agent claude|codex|copilot] [--model <name>] <ticket>...`. Use the
   agent and model the user names; otherwise leave them out (the defaults are `TP_AGENT` and
   `TP_MODEL`). A run takes 3 to 20 minutes per ticket: start it as a background job if your
   terminal can, and check back when it ends, not every few seconds. Give it a timeout of at
   least 30 minutes per ticket.

## Report

Read the last lines of the output. Reply with one line per ticket, then what the user can do:

| Line starts with | Tell the user |
|---|---|
| `DONE` | The PR link. Reviewing and merging it is theirs. |
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | The plan waits in `backlog/plans/<id>/`. Show its `summary.md`. Their choices: build it (`ticket-to-pr --approve <id>`), change it (their notes go in `backlog/plans/<id>/feedback.md`, then `ticket-to-pr <id>`), or a coworker's review (`ticket-to-pr --plan-pr <id>`). |
| `PLANNED` | A draft PR holds the plan for a coworker. Comments there revise it; the `plan-approved` label builds it on the next run. |
| `NOT DONE` | The reason, and the run folder it names. For a failed gate, show the end of `gate.log` there. Ask whether to change the ticket and rerun, or leave it. |

Write the user's notes into `feedback.md` word for word when they ask you to; that file is input
to the runner, not code.
