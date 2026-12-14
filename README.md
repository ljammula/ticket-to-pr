# ticket-to-pr

A markdown ticket goes in; a pull request comes out for a person to review.

An agent (Claude Code, Codex, or one you add) works the ticket test-first. The PR opens only after
the repo's gate passes, and you review and merge. Nothing merges without you.

Two ways to run it:
- **On your Mac** with [`local/run.sh`](local/README.md) (Go, Python and Node repos): the agent works
  in a container that cannot read your keys, on your own Claude or Codex subscription, and tests
  that need keys run only after you review.
- **On GitHub Actions** (Go repos): a throwaway runner; CI runs the gate again with a secret scan and
  Claude reviews the PR.

## What is in here

| Path | What it is |
|---|---|
| `.github/workflows/ticket.yml` | Reusable: runs one ticket and opens the PR |
| `.github/workflows/review.yml` | Reusable: Claude reviews a PR against its ticket and `AGENTS.md` |
| `.github/workflows/fix.yml` | Reusable: `@claude <what to fix>` on a PR pushes a fix |
| `template/` | Files `install.sh` copies into a repo: workflow stubs that call the above, `scripts/check.sh` (the gate), CI, agent settings, the `tdd` and `before-done` skills, the ticket template |
| `INSTALL.md` | How to install the kit in a repo, for a person or an agent |
| `install.sh` | Copies `template/` into a repo without overwriting anything, then prints the setup steps (`--stack go\|python\|node`, `--local`) |
| `local/` | The local runner: `run.sh` (tickets to PRs), `live.sh` (key-using tests after review), the container image |
| `stacks/` | The Python and Node gates (`scripts/check.sh`); Go's is in `template/` |

## Install in a repo

[`INSTALL.md`](INSTALL.md) has the steps, written so a person or a coding agent can follow them.
The short way is to ask your agent:

> Install ticket-to-pr on `<path to repo>` by following `~/code/ticket-to-pr/INSTALL.md`. Open a PR
> with the result; do not merge it.

By hand, it comes down to:

```bash
./install.sh --local /path/to/repo           # or without --local for GitHub Actions (Go)
# make scripts/check.sh the repo's real gate, add .ticket-to-pr/compose.yml if tests need services
local/run.sh --gate-only /path/to/repo       # until it prints GATE PASSED
# describe the repo in AGENTS.md, open a PR, merge, protect main
```

Add `--hook` to also install a git pre-push hook that runs `scripts/check.sh` before every push
(skip it once with `git push --no-verify`).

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

## Update a repo to the latest kit

The workflows update by themselves within a major tag. `@v2` adds Copilot, the ownership line, the
outcome check and the complexity report; a repo moves to it by changing `@v1` to `@v2` in its
`.github/workflows/ticket.yml` (and adding `copilot` to the agent options to offer it). `v1` stays as
it was. The copied files that every repo shares (the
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

Repos call the workflows at `@v1`. Try a change on `ljammula/ticket-to-pr-sandbox` first, then move the tag:
`git tag -f v1 && git push -f origin v1`.

## Limits

- The repo's own review is the last gate. The agent's PR can be wrong; the gate and review catch a lot, not everything.
- Planning (every ticket; `plan: review|skip`, `.ticket-to-pr/plan-paths`) runs on the local runner only so far: [local/README.md](local/README.md#plan-before-code).
- On Actions, Go only: the runner setup assumes Go and golangci-lint. Python and Node run locally.
- Workflows in a company org cannot call this personal repo; fork it into the org.
