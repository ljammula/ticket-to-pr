# The Mac runner

`run.sh` works your tickets on your Mac, one at a time, and opens a PR for each one that passes
the repo's gate. Use it when GitHub Actions or repo secrets are not an option, or when some tests
need keys that live only on your Mac.

```
ticket.md ─► fresh clone ─► plan ─► agent in a container (no keys) ─► guard ─► gate (no keys)
          ─► one retry if the gate fails ─► push + PR ─► you review
          ─► live.sh: tests that need keys, on the code you reviewed ─► result on the PR
```

## Set up

The one-command install in the [README](../README.md#install) does this. By hand:

```bash
brew install colima docker docker-compose jq gh
colima start ticket-to-pr --cpu 4 --memory 4 --disk 60   # run.sh starts this VM again after a restart
```

Then sign in one agent: see [Sign in an agent](../README.md#sign-in-an-agent-once-per-mac).

**Behind a TLS-inspecting proxy** (Zscaler, Netskope and the like), the Mac trusts the proxy's root
certificate but the container would not: the image build fails with `curl: (60) SSL certificate
problem`. Put that root certificate, as a PEM file ending in `.crt`, in `~/.cache/ticket-to-pr/ca/`;
the next run rebuilds the image to trust it (TLS checks stay on). With Zscaler there is nothing to
do: the first run finds its root in the keychain and puts it there. To export another one:

```bash
mkdir -p ~/.cache/ticket-to-pr/ca
security find-certificate -a -c "<the root's name>" -p > ~/.cache/ticket-to-pr/ca/proxy-root.crt
```

In the repo, these optional files tell the runner more. The agent cannot change any of them.

| File | What it is |
|---|---|
| `.ticket-to-pr/compose.yml` | Services the tests need (Postgres, Kafka, ...). Started for the agent and the gate. No keys. |
| `.ticket-to-pr/memory` | Memory for a heavy repo, such as `6g`. |
| `.ticket-to-pr/plan-paths` | Risky paths whose plans you approve first. See [Plan before code](#plan-before-code). |
| `scripts/check-live.sh` | Tests that need keys. Runs only through `live.sh`. |
| `.ticket-to-pr/secrets` | The key names `check-live.sh` needs, one per line. |

## Run tickets

From inside the repo:

```bash
ticket-to-pr T-001                          # the ticket backlog/T-001-*.md; Claude, its default model
ticket-to-pr T-001 T-002 T-003              # several tickets, in turn
ticket-to-pr --agent codex --model gpt-5.6-luna T-002   # pick the agent and model
ticket-to-pr --gate-only                    # just run the gate
```

A ticket is its id (`T-001`) or its file. Set your usual agent and model once, in `~/.zshrc`:
`export TP_AGENT=copilot` and `export TP_MODEL=<name>`; `--agent` and `--model` still win.

`ticket-to-pr` is a two-line command that `get.sh --local` puts in `~/.local/bin`; it runs
`~/.ticket-to-pr/local/run.sh`. Without it, or from another folder, the long form works:
`~/.ticket-to-pr/local/run.sh [options] /path/to/repo T-001`. To add the command to an older
install, run `bash ~/.ticket-to-pr/get.sh --local` in the repo (it changes nothing that exists).

| Option | What it does |
|---|---|
| `--agent claude\|codex\|copilot` | Which agent works the ticket. Default: `TP_AGENT`, else `claude`. |
| `--model <name>` | The agent's model. Default: the agent's own. A name the agent doesn't offer fails the ticket. |
| `--no-pr` | Stop after the commit, without pushing. |
| `--approve` | Build a plan you have reviewed. See [Review a plan](#review-a-plan). |
| `--plan-pr` | Put the plan in a draft PR for a coworker to review. |
| `--rebuild` | Rebuild the container image, after a kit update. |
| `--gate-only` | Run the repo's gate as a ticket's gate would, on the working tree as it is. |

A run works on the default branch as origin has it, not on your checkout.

**The kit, local or committed.** A local kit (the default with `--local`) is in the repo's
`.ticket-to-pr/kit/`, ignored by git. Each run copies it into its clone:
- the gate, the skills and the standards go to their usual paths;
- the kit's `AGENTS.md` goes after the repo's own `AGENTS.md`, if the repo has one;
- `.ticket-to-pr/compose.yml` and `plan-paths` come from your checkout.

None of it is committed. Files the repo tracks are put back before the guard reads the change. The
gate is copied in fresh before it runs, so an agent cannot weaken it. The plan is not committed
either: it stays in the run's folder. A committed kit (`install.sh --commit`, or Actions) is read
from the default branch instead. If it isn't merged there, the run stops before any agent starts and
names the missing files.

Tests that need keys (`local/live.sh`, `scripts/check-live.sh`) read their settings from the
default branch, so for now they need a committed kit.

A ticket is any markdown file with `status: ready`, usually `backlog/T-*.md`. With a committed
kit, a ticket merged in `backlog/` is set to `in-review` by its PR. Otherwise the PR body carries
the ticket.

Each run keeps its logs, summary and clone in `~/.cache/ticket-to-pr/runs/`.

If the default branch has a pull request template (`.github/`, the root or `docs/`, as GitHub picks
it), every PR the runner opens or updates keeps all of it. The summary goes under the first heading
about a summary or description, the ticket and `Closes #N` under one about the issue or context,
and the gate's result, what has not run, and the ticket's outcome under one about testing or
verification. What finds no heading goes in a `## ticket-to-pr` section at the end. The runner ticks
no checkbox: those are the reviewer's. With no template, the body is the runner's own layout.

### Tests that need keys

After you have reviewed a PR's diff:

```bash
~/.ticket-to-pr/local/live.sh /path/to/repo 42     # PR #42
```

It runs the repo's `scripts/check-live.sh` on the PR's code, with the keys named in
`.ticket-to-pr/secrets` on the default branch, and posts the result to the PR. Save each key once
in the keychain:

```bash
security add-generic-password -s ticket-to-pr -a <NAME> -w
```

Use test keys with a spending cap: the PR's code runs with them.

## Plan before code

Every ticket gets a plan first, unless it says `plan: skip`. The agent writes only the plan:
research questions, research, a design discussion with open questions and recommendations, and an
outline of testable phases. It lands in `backlog/plans/<ticket id>/`, next to the ticket, and stays
there: the folder is gitignored, so no PR carries a plan. After the build, `built.md` in it names the
PR, and running the ticket again plans it afresh.

| When | What happens |
|---|---|
| No `plan:` field, or `plan: review` (the default) | The plan is saved in your checkout, not committed, and the run stops, printing what to do next. |
| `plan: auto` | The code is built straight away, unless the plan touches a path in `.ticket-to-pr/plan-paths`: then it waits as above. |
| `plan: skip` | No plan: the code is built straight away. |

In `.ticket-to-pr/plan-paths`, put one glob per line, such as `migrations/*`, `*.proto` or
`internal/models/*`, for the `plan: auto` tickets. Here `*` also matches `/`, so a line with just
`*` makes those wait too.

### Review a plan

A waiting plan is in your checkout at `backlog/plans/<ticket id>/`, next to the ticket. The folder is
gitignored, so it never shows up as a change. Read the plan, and edit it directly if you want to
change it. Then:

| To | Run |
|---|---|
| Build it as it is now | `run.sh --approve <repo> <ticket>` |
| Have the agent revise it | Write notes in `backlog/plans/<ticket id>/feedback.md`, then `run.sh <repo> <ticket>` |
| Get a coworker's review | `run.sh --plan-pr <repo> <ticket>` |

With `--approve`, the build follows your edited plan, and any `feedback.md` you left. The PR says the
plan was reviewed. The folder then holds the plan as built, your feedback and `built.md`.

### A coworker reviews the plan

`--plan-pr` opens a draft PR titled `Plan: T-…` with the plan and no code. It sends the plan that
is waiting, or plans the ticket first. After that, comment or label the PR, then run the same
command again (without `--plan-pr`):

| On the draft PR | The next run |
|---|---|
| New comments | Revises the plan, pushes it and comments on the PR. |
| The `plan-approved` label | Builds the plan on the same branch and takes the plan files off it, so the merge brings only code. The comments count as decisions. The PR becomes ready for review. |
| Nothing new | Says the plan is waiting, and stops. |
| The code is already there | Says so, and stops. Merge or close the PR first. |

Only comments from people with write access reach the agent. Private repos on GitHub Free have no
draft PRs, so the plan PR is a normal PR titled `Plan: …`.

A PR that changes a risky path without a reviewed plan opens with a warning to read the code.

Copilot's free plan has about 50 premium requests a month, and planning doubles the requests per
ticket. Use `plan: skip` on small tickets there, or plan with another agent.

## What the agent can reach

The agent runs in a container that sees only the ticket's fresh clone and an empty home folder.
It runs as your user, with no extra privileges, no host environment, no `/Users`, and no docker
socket. It doesn't see the clone's real `.git`: a throwaway copy stands in, so nothing it does to
git touches your Mac. Its only credential is its own sign-in.

The gate runs in the same kind of container, without even the sign-in. Your keys reach a container
only through `live.sh`, after you have read the diff, and only the names the default branch lists
in `.ticket-to-pr/secrets`.

The container does have network access, because the agent needs its API and package registries.
That means it can reach services listening on your Mac.

### Private Go modules

The container has no Git credentials, so it cannot download a private module itself. When
`go env GOPRIVATE` is set on your Mac and the repo has a `go.mod` at its root, each run first
downloads what the default branch's `go.mod` needs, with your own sign-in, and loads it into the
container's module cache. The agent and the gate get `GOPRIVATE` too. A private module the agent
adds fails to download, and its name is never sent to a public proxy: add it on the default branch
first. Modules stay in the runner's cache volume, which every repo's runs on this Mac share.

## Settings

All optional, as environment variables:

| Variable | Default | What it sets |
|---|---|---|
| `TP_HOME` | `~/.cache/ticket-to-pr` | Where runs and logs go |
| `TP_IMAGE` | `ticket-to-pr-agent:4` | The container image. For an extra system tool, build `FROM ticket-to-pr-agent:4` and point this at it. |
| `TP_AGENT_TIMEOUT` | `3600` | Seconds per agent attempt |
| `TP_GATE_TIMEOUT` | `1800` | Seconds for the gate |
| `TP_BOX_MEMORY` | `3g` | Memory for one run, overriding `.ticket-to-pr/memory` |
| `TP_CA_DIR` | `$TP_HOME/ca` | Extra root certificates (`*.crt`) the container trusts. An empty folder turns off the Zscaler lookup. |

Memory: each container gets 3 GB, in a 4 GB VM. When a repo asks for more in
`.ticket-to-pr/memory`, the runner restarts the VM with that much plus 1 GB for the repo's
services (about a minute). It never shrinks the VM on its own; to shrink it:

```bash
colima stop ticket-to-pr && colima start ticket-to-pr --memory 4
```

A gate killed for lack of memory exits with code 137: raise the repo's `.ticket-to-pr/memory`.

## The gates

`install.sh` copies the gate for the repo's stack to `scripts/check.sh`:

- **Go** (`stacks/go/check.sh`): `go mod tidy`, gofmt, go vet, golangci-lint on new code, build,
  tests with the race detector and coverage, govulncheck (advisory: it reports, it does not fail).
- **Python** (`stacks/python/check.sh`): uv, ruff on changed files, mypy if configured, pytest,
  pip-audit.
- **Node** (`stacks/node/check.sh`): the repo's lint, typecheck, build and test scripts, then the
  package manager's audit.

## How it is built

| File | What it does |
|---|---|
| `run.sh` | The ticket flow: clone, plan, agent, guard, gate, one retry, commit, PR. Also `--gate-only`. |
| `live.sh` | Tests that need keys, on a PR after review. |
| `lib/box.sh` | Settings, the image, the container and the repo's services. |
| `lib/guard.sh` | What a change may not do: touch protected paths, delete or skip tests. |
| `lib/gomod.sh` | Private Go modules: downloaded on your Mac, loaded into the container's cache. |
| `lib/plan.sh` | The planning step: when a ticket gets a plan, where it waits for review, the draft PR for a coworker. |
| `vendor/rpi/` | HumanLayer's [rpi](https://github.com/humanlayer/skills) skill (MIT), pinned in `vendor/rpi/SOURCE`. The agent plans and builds with it. |
| `agents/<name>.sh` | One file per agent. To add one, see [`agents/README.md`](agents/README.md). |
| `Dockerfile` | The container's toolchains (Go, uv, Node) and the agents' CLIs. |
