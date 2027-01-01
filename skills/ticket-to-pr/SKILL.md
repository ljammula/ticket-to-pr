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
- Run `--approve`, `--revise` or `--revise-all`, add the `plan-approved` label, or rerun with a changed ticket unless the user
  asked for that in this conversation.
- Install or update the kit, or change `.ticket-to-pr/` settings, without the user's yes.

## Run

1. In the repo's root: `ticket-to-pr doctor` (with `--agent <name>` when the user names one). It checks
   the agent and reviewer a run would use, from the same settings. On a ❌, show its fix and stop. If it names your
   terminal's sandbox, ticket-to-pr has to run outside it: ask the user to approve that. No
   `ticket-to-pr` command at all: the setup is
   `curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local`;
   offer it, do not run it.
2. The ticket: a markdown file with `id`, `title` and `status: ready`, or an id that finds
   `backlog/<id>-*.md`, or a GitHub issue the user names: `ticket-to-pr --issue <number>`. When that stops because its
   author cannot write to the repo, show the user the file; only they decide to set `status: ready`. When the user describes the work instead, write the ticket from
   `backlog/TEMPLATE.md` (or `.ticket-to-pr/kit/backlog/TEMPLATE.md`), show it, and run it only
   after they agree.
3. Start it: `ticket-to-pr [--agent claude|codex|copilot|opencode|pi] [--model <name>] <ticket>...`.
   Use the agent and model the user names; otherwise leave them out (the defaults are `TP_AGENT` and
   `TP_MODEL`, from the user's shell or settings files). `opencode` and `pi` drive a model the user
   serves (`TP_LOCAL_MODEL_URL`). Never pick `external`: it waits for someone to edit the run's clone.
   Other settings (`TP_BEST_OF=3`, `TP_REVIEW_AGENT=codex`, `TP_TESTS_FIRST=on`; the list is under Settings in
   the kit's `local/README.md`) go before the command, and only when the user asks. A run takes 3 to 20 minutes per ticket: start it as a background job if your
   terminal can, and check back when it ends, not every few seconds. Give it a timeout of at
   least 30 minutes per ticket.

## Report

The command exits 0 when every ticket ended `DONE`, `ANSWERED` or `ALREADY BUILT`, or its plan waits; `NOT DONE`, `NO CHANGE`,
`NEEDS HUMAN` and `NO COMMENTS` make it exit non-zero. `doctor` exits 1 only for a ❌, never for a ⚠️. For numbers (minutes, cost, review
findings) read `result.tsv` in the run folder the output names, not the prose.

Read the last lines of the output. Reply with one line per ticket, then what the user can do:

| Line starts with | Tell the user |
|---|---|
| `DONE` | The PR link, and that it is a draft: after reading it they mark it ready (`gh pr ready <n>` or its Ready for review button). A draft holds back only CI jobs that check for one (`github.event.pull_request.draft == false`, as the kit's workflows do): the repo's own `pull_request` jobs without that check, and `on: push` jobs with no branch filter, run the agent's code as soon as its `ticket/<slug>-<agent>-<stamp>` branch is pushed. `(ready for review)` instead when `TP_PR_READY=1`. Reviewing and merging it is theirs. |
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | The plan, in the chat: see [Review a plan](#review-a-plan). |
| `PLANNED`, or a `PLAN` line with a PR link (`PLAN WAITING`, `PLAN REVISED`, `PLAN UNCHANGED`) | A draft PR holds the plan for a coworker: the link. Comments there revise it on the next run; the `plan-approved` label builds it. |
| `ALREADY BUILT` | Nothing was built: the ticket has an open PR, or the run finished opening the PR of an interrupted one. The link. To change that PR they comment on it and ask for a revision; merging or closing it lets the ticket run again. |
| `NO CHANGE` | The agent changed no file; no PR. Show the summary printed under the line: it may be the answer to a question. |
| `NEEDS HUMAN` | The agent stopped without a change and asks a person to decide; no PR. Show the reason printed under the line, and ask whether to change the ticket and rerun. When it says `Recovered <PR link>` instead, a PR is open: give the link, and have them compare the saved plan with it before any other build. |
| `NOT DONE` | The reason, and the run folder it names. For a failed gate, show the end of `gate.log` there. Ask whether to change the ticket and rerun, or leave it. |
| `INTERRUPTED` | The run was stopped (Ctrl-C, a closed terminal or `kill`) before this ticket ended. Ask whether to run it again. |
| `BASE GATE FAILED` | No ticket ran: the gate already fails on the default branch, before any change (the base or the box, not a ticket). Show the end of the `gate.log` it names. If the user's ticket is the one that makes the base pass, offer to rerun it with `--no-base-gate`, and say its PR will note the skip; otherwise the base gets fixed first. Never add the flag to other tickets on your own. |

When the user wants the PR changed: they comment on it and say "revise it", then `ticket-to-pr --revise <ticket>`. When
they tell you the changes instead, offer to post their words, as they said them, as a comment on the PR first. It ends
in `DONE` (same PR), `ANSWERED` (its answer is on the PR, no commit), `NO COMMENTS` (no new comment or failed check) or `NOT DONE`.

Asked what is running, or what waits for them ("what needs me?"): run `ticket-to-pr status` and show its list. It
covers every repo on the machine and starts nothing.

## Review a plan

Every plan waits for the user unless the ticket says `plan: auto` or `plan: skip`, or, for a ticket with no `plan:` line, the repo's `TP_PLAN` says so (by default an easy ticket gets no plan). The plan is in
`.ticket-to-pr/plans/<id>/`: `summary.md`, a design discussion (`04-*`) and an outline (`05-*`). The
user reviews it here, so bring it to them; don't just name the folder. In at most 25 lines:

1. Why it waits: the reason on the `PLAN READY` line.
2. The approach: `summary.md`, or the design discussion's desired end state, in 2 or 3 lines.
3. Each item under `## Design Questions`: the question, its options in a few words, and which
   one the plan picked. These are the decisions the user is there for.
4. The outline's `## Phase` headings, one line each.
5. The folder, and the next step: "Edit the plan files there if you want, then say build."
   (`REVIEW.md` in the folder lists the same steps; it is not part of the plan.)

Then ask, and do what they answer:

| They say | You do |
|---|---|
| Approve it ("go", "build it", "done editing") | `ticket-to-pr --approve <ticket>`: it builds the plan files as they stand, their edits included. |
| Answers or changes, then build ("Q1 B, then build") | Write their words to `.ticket-to-pr/plans/<id>/feedback.md`, then `ticket-to-pr --approve <ticket>`: the build follows `feedback.md` over the plan. |
| Changes to see first ("revise it: …") | Write their words to `feedback.md`, then `ticket-to-pr <ticket>`. The plan is revised and waits again: show it the same way. |
| A coworker should review it | `ticket-to-pr --plan-pr <ticket>` |

`<ticket>` is the same id or path the run started with, and every command keeps the options it
started with (`--agent`, `--model`, `--no-pr`). Write the user's words into `feedback.md`
as they said them, with the question they answer; that file is input to the runner, not code. Don't
edit the plan's other files: the user edits them, or the planning agent revises them.
