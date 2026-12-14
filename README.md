# ticket-to-pr

A markdown ticket goes in; a pull request comes out for a person to review.

An agent (Claude Code, Codex, GitHub Copilot, or one you add) works the ticket test-first, on the
model you pick or the agent's default. The PR opens only after
the repo's gate passes, and you review and merge. Nothing merges without you.

Two ways to run it:
- **On your Mac** with [`local/run.sh`](local/README.md) (Go, Python and Node repos): the agent works
  in a container that cannot read your keys, on your own Claude, Codex or Copilot subscription, and tests
  that need keys run only after you review.
- **On GitHub Actions** (Go and Python repos): a throwaway runner; CI runs the gate again with a secret scan and
  Claude reviews the PR.

## What is in here

| Path | What it is |
|---|---|
| `.github/workflows/ticket.yml` | Reusable: runs one ticket and opens the PR |
| `.github/workflows/review.yml` | Reusable: Claude reviews a PR against its ticket and `AGENTS.md` |
| `.github/workflows/fix.yml` | Reusable: `@claude <what to fix>` on a PR pushes a fix |
| `template/` | Files `install.sh` copies into a repo: workflow stubs that call the above, CI, agent settings, the `tdd` and `before-done` skills, the ticket template |
| `INSTALL.md` | How to install the kit in a repo, for a person or an agent |
| `AGENTS.md` | For an agent pointed at this repo: installing the kit, or changing it and releasing `v2` |
| `install.sh` | Copies `template/` into a repo without overwriting anything, then prints the setup steps (`--stack go\|python\|node`, `--local`) |
| `local/` | The local runner: `run.sh` (tickets to PRs), `live.sh` (key-using tests after review), the container image |
| `stacks/` | The gate for each stack (`go`, `python`, `node`), installed as the repo's `scripts/check.sh` |

## Install in a repo

One command, from the repo's folder (drop `--local` for GitHub Actions):

```bash
cd <repo>
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

It puts the kit in `~/.ticket-to-pr` (or updates it), on a Mac installs what the local runner
needs (colima, docker, jq, gh and the runner's VM; only what is missing), then copies the kit into
the repo. Any `install.sh` option passes through (`--stack`, `--review`, `--hook`).

[`INSTALL.md`](INSTALL.md) has the steps, written so a person or a coding agent can follow them.
The short way is to ask your agent:

> Install ticket-to-pr on `<path to repo>` by following https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Open a PR
> with the result; do not merge it.

By hand, it comes down to:

```bash
./install.sh --local /path/to/repo           # or without --local for GitHub Actions (Go, Python)
# make scripts/check.sh the repo's real gate, add .ticket-to-pr/compose.yml if tests need services
local/run.sh --gate-only /path/to/repo       # until it prints GATE PASSED
# describe the repo in AGENTS.md, open a PR, merge, protect main
```

Add `--hook` to also install a git pre-push hook that runs `scripts/check.sh` before every push
(skip it once with `git push --no-verify`).

## Quick reference

```bash
# On your Mac (any agent, any model; empty --model = the agent's default)
~/.ticket-to-pr/local/run.sh --agent claude --model sonnet /path/to/repo backlog/T-007-thing.md
~/.ticket-to-pr/local/run.sh --agent codex  --model gpt-5.6-luna /path/to/repo backlog/T-007-thing.md

# On GitHub Actions, from the repo
gh workflow run ticket.yml -f ticket=backlog/T-007-thing.md -f agent=codex -f model=gpt-5.6-luna

# Is a repo set up right?
~/.ticket-to-pr/install.sh --update --check /path/to/repo && ~/.ticket-to-pr/local/run.sh --gate-only /path/to/repo
```

## Run a ticket

1. Copy `backlog/TEMPLATE.md` to `backlog/T-NNN-short-name.md`, fill it in, set `status: ready`, merge it.
   For the board, add `Closes #<issue>` to it.
2. On your Mac: `local/run.sh --agent codex /path/to/repo backlog/T-NNN-short-name.md` (or `--agent claude`,
   `--agent copilot`). The ticket is planned first; see [Plan before code](local/README.md#plan-before-code).
   On Actions: Actions tab, **Ticket to PR**, give the ticket path and pick the agent, or
   `gh workflow run ticket.yml -f ticket=backlog/T-NNN-short-name.md -f agent=claude`.
3. Optional: pick the agent's model with `--model <name>` (Mac) or the **model** field / `-f model=<name>`
   (Actions), for example `sonnet` for Claude or `gpt-5.6-luna` for Codex. Empty means the agent's
   default. The PR says which model worked it. A name the agent does not offer fails the ticket at
   once. Copilot Free has no model picker, so it refuses every name but `auto`: leave it empty there.

## Pick the reviewer

Every PR gets reviewed against the **Code Review Rules** in the repo's `AGENTS.md` (the kit writes
them). Pick who applies them when you install; `install.sh` asks, or pass `--review`:

| `--review` | What it uses | Turn it on |
|---|---|---|
| `claude` (default on Actions) | `claude-review.yml` on every PR | Claude GitHub App + secret `CLAUDE_CODE_OAUTH_TOKEN` |
| `copilot` | GitHub's own Copilot code review | Settings > Rules > Rulesets: "Automatically request Copilot code review" |
| `codex` | Codex's own GitHub code review | Connect the repo to Codex, then Codex settings > Code review > Automatic review |
| `none` (default with `--local`) | you review | — |

Several at once: `--review copilot,codex`. Copilot and Codex read `AGENTS.md` themselves, so they
need no workflow. To switch later, delete or add `.github/workflows/claude-review.yml` and flip the
other reviewer's setting. Copilot needs a plan with code review (Copilot Free on a personal repo did
not review); Codex reviews count against your ChatGPT plan's review limit.

## Update a repo to the latest kit

The workflows update by themselves within a major tag. `@v2` adds Copilot, the ownership line, the
outcome check and the complexity report; a repo moves to it by changing `@v1` to `@v2` in its
`.github/workflows/ticket.yml`, then copying in the `agent` options and the `model` input from
[`template/.github/workflows/ticket.yml`](template/.github/workflows/ticket.yml) (with `model: ${{ inputs.model }}`
under `with:`). `install.sh --update --check` flags a stub that lacks them. `v1` stays as it was. The copied files that every repo shares (the
standards, the `tdd` and `before-done` skills, the ticket template) update with:

```bash
./install.sh --update /path/to/repo
```

It never touches the files a repo tunes for itself (`scripts/check.sh`, `.golangci.yml`, `AGENTS.md`);
it lists them if they differ from the template, for you to compare. To see what is stale without
changing anything, add `--check` (exit 1 if anything is). With `local/run.sh --gate-only <repo>`
it is the kit's health check: [`INSTALL.md`](INSTALL.md#is-my-repo-healthy).

## Check locally before pushing

- In a repo: `git fetch origin && ./scripts/check.sh` runs the same gate as CI. `SKIP_INTEGRATION=1` skips integration tests for a quick pass.
- In this kit: `actionlint` checks every workflow; CI runs it too.

## Changing the kit

An agent (or a person) changing the kit follows [`AGENTS.md`](AGENTS.md). In short: repos call the workflows at `@v2` (`@v1` is frozen). Try a change on `ljammula/ticket-to-pr-sandbox`
(Go) or `ljammula/ticket-to-pr-sandbox-py` (Python) first, from a trial branch whose stub calls your
branch, then merge and move the tag: `git tag -f v2 && git push -f origin v2`.

## Limits

- The repo's own review is the last gate. The agent's PR can be wrong; the gate and review catch a lot, not everything.
- Planning (every ticket; `plan: review|skip`, `.ticket-to-pr/plan-paths`) runs on the local runner only so far: [local/README.md](local/README.md#plan-before-code).
- On Actions, Go and Python are proven; Node runs on the local runner (not yet tried on Actions).
- Copilot Free has no model picker: it refuses every `--model` but `auto`. Paid plans are not yet tried.
- A company org that allows only its own actions cannot call this repo's workflows; fork it into the
  org and point the stubs at the fork.
