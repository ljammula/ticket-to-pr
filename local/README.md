# Local runner

Work markdown tickets on your Mac and get a PR for each one that passes the repo's gate, while you
do something else. For repos where GitHub Actions or repo secrets are not an option, and for code
whose tests need keys that live only on your Mac.

```
ticket.md ─► fresh clone ─► agent in a box (no keys) ─► guard ─► gate in a box (no keys)
          ─► one retry with the gate log if it fails ─► push + PR ─► you review
          ─► live.sh: tests that need keys, on the code you reviewed ─► result on the PR
```

## What the agent can and cannot reach

The agent (Claude Code, Codex or Copilot) runs in a container that sees only the ticket's fresh clone and
an empty home folder. It runs as your user id with no capabilities, no host environment, no
`/Users`, no docker socket, and not the clone's real `.git` (a throwaway copy stands in, so
nothing it does to git runs on your Mac). Its only credential is its own sign-in. The gate runs in
the same kind of box without even that. Your keys reach a box only through `live.sh`, after you
have read the diff, and only the names the default branch lists in `.ticket-to-pr/secrets`.

Limits: the box has network access (the agent needs its API and package registries), so it can
reach services listening on your Mac. Keys used by `live.sh` should be test keys with a spending
cap: the reviewed code runs with them.

## How it is built

| File | What it does |
|---|---|
| `run.sh` | The ticket flow: clone, agent, guard, gate, one retry, commit, PR. Also `--gate-only`. |
| `live.sh` | Tests that need keys, on a PR after review. |
| `lib/box.sh` | Shared: settings, the image, the box (container) and the repo's compose services. |
| `lib/guard.sh` | What a change may not do: protected paths, deleted or skipped tests. |
| `lib/plan.sh` | The planning phase: when a ticket gets a plan, the plan's draft PR, review comments. |
| `vendor/rpi/` | HumanLayer's [rpi](https://github.com/humanlayer/skills) skill (MIT), pinned in `vendor/rpi/SOURCE`; the agent plans and builds with it. |
| `agents/<name>.sh` | One file per agent (`claude`, `codex`, `copilot`). Adding one, such as pi: [`agents/README.md`](agents/README.md). |
| `Dockerfile` | The box's toolchains (Go, uv, Node) and the agents' CLIs. |

## Set up once

`get.sh --local` (the one-command install in the main README) does this; by hand:

```bash
brew install colima docker docker-compose jq gh
colima start ticket-to-pr --cpu 4 --memory 4 --disk 60   # run.sh finds and starts this VM by itself
```

Agent sign-in, one of:
- Codex: `codex login` (the runner gives the box a copy of `~/.codex/auth.json` and hands a refreshed one back).
- Claude: `claude setup-token`, then `security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w` and paste it.
- Copilot: a fine-grained token with only **Copilot Requests**, saved as `COPILOT_GITHUB_TOKEN` the same way (steps at the top of [`agents/copilot.sh`](agents/copilot.sh)).

Pick the model per run with `--model <name>`; without it the agent uses its default.

## Set up a repo

```bash
<kit>/install.sh --local /path/to/repo     # --stack go|python|node if it cannot tell
```

Then make `scripts/check.sh` the repo's real gate, prove it with `local/run.sh --gate-only /path/to/repo`
(the gate in the box, as tickets run it), describe the repo in `AGENTS.md`, and merge. Steps:
[`../INSTALL.md`](../INSTALL.md). Optional:

| File | What it is |
|---|---|
| `.ticket-to-pr/compose.yml` | Local services the tests need (Postgres, Langfuse, ...). Started for the agent and the gate; no keys. |
| `scripts/check-live.sh` | Tests that need keys. Runs only through `live.sh`. |
| `.ticket-to-pr/secrets` | The key names `check-live.sh` needs, one per line. Values come from the keychain: `security add-generic-password -s ticket-to-pr -a NAME -w`. |

All three are protected: the agent may not change them.

## Settings

Environment variables, all optional: `TP_HOME` (runs and logs, default `~/.cache/ticket-to-pr`),
`TP_IMAGE` (the box image, default `ticket-to-pr-agent:2`; for an extra system tool, build an image
`FROM ticket-to-pr-agent:2` and set this), `TP_AGENT_TIMEOUT` (seconds per agent attempt, 3600),
`TP_GATE_TIMEOUT` (seconds for the gate, 1800). `run.sh --rebuild` rebuilds the image after a kit
update.

Memory: each box gets 3 GB, in a 4 GB VM. A heavier repo asks for more in
`.ticket-to-pr/memory` (one line, such as `6g`; protected, so an agent cannot change it). The runner
then makes sure the VM has that plus 1 GB for the repo's services, restarting it bigger when needed
(about a minute). It never shrinks it by itself: `colima stop ticket-to-pr && colima start
ticket-to-pr --memory 4`. `TP_BOX_MEMORY=6g` overrides it for one run. A gate killed for memory
exits 137: raise the repo's file.

## Run tickets

```bash
<kit>/local/run.sh --agent codex /path/to/repo ~/tickets/T-001-*.md     # default agent: claude
<kit>/local/run.sh --agent claude --model sonnet /path/to/repo T-002.md  # default model: the agent's
<kit>/local/live.sh /path/to/repo 42                                    # after reviewing PR #42
```

A ticket can be any markdown file (the PR body then carries it), or a `backlog/T-*.md` with
`status: ready` on the default branch (the PR flips it to `in-review`). Tickets run one at a time.
Each run keeps its logs, summary and clone in `~/.cache/ticket-to-pr/runs/`. `--no-pr` stops
after the commit.

## Plan before code

Every ticket gets a plan first, unless it says `plan: skip`. The agent writes, and changes nothing else:
research questions, research, a design discussion with its open questions and recommendations,
and an outline of testable phases, in `.agents/artifacts/<ticket id>/`.

| The plan | What happens |
|---|---|
| The ticket says `plan: review`, or the plan touches a risky path | A draft PR `Plan: T-…` with the plan and no code; the run stops. |
| Anything else (`plan: auto`, the default) | It is built straight away; the PR carries the plan. |

Risky paths: `.ticket-to-pr/plan-paths`, one glob per line (`*` also matches `/`), for example
`migrations/*`, `*.proto`, `internal/money/*`. A line `*` makes every plan wait for review.

Then run the same command again (the runner records when it last read the comments, so comments
made while it works are read on the next run):

- **New comments** on the draft PR (from people who can write to the repo; nobody else's reach the
  agent): the plan is revised and pushed, with a comment saying so.
- **The `plan-approved` label**: the plan is built on the same branch; the PR gets the code and
  becomes ready for review. Your comments count as decisions.
- **Neither**: it says the plan is waiting, and does nothing.
- **The code is on the PR already**: it says so and does nothing; merge or close the PR first.

Only comments from people with write access reach the agent. Where draft PRs are not available
(private repos on GitHub Free), the plan PR is a normal PR titled `Plan: …`.

On Copilot's free plan (about 50 premium requests a month) planning doubles the sessions per
ticket: use `plan: skip` on small tickets, or plan with another agent.

A PR that changes a risky path without a reviewed plan opens with a warning to read the code.

Gates: `stacks/python/check.sh` (uv, ruff on changed files, mypy if configured, pytest,
pip-audit), `stacks/node/check.sh` (the repo's lint, typecheck, build and test scripts, then the
package manager's audit), and `stacks/go/check.sh`.
