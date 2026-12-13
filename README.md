# ticket-to-pr

A markdown ticket goes in; a pull request comes out for a person to review.

An agent (Claude Code or Codex) works the ticket on a throwaway GitHub Actions runner, test-first.
The PR opens only after the repo's gate passes. CI runs the gate again with a secret scan, Claude
reviews the PR, and you review and merge. Nothing merges without you.

Two ways to run it: on GitHub Actions (Go repos), or on your Mac with
[`local/run.sh`](local/README.md) (Go, Python and Node repos), where the agent works in a container
that cannot read your keys, and tests that need keys run only after you review.

## What is in here

| Path | What it is |
|---|---|
| `.github/workflows/ticket.yml` | Reusable: runs one ticket and opens the PR |
| `.github/workflows/review.yml` | Reusable: Claude reviews a PR against its ticket and `AGENTS.md` |
| `.github/workflows/fix.yml` | Reusable: `@claude <what to fix>` on a PR pushes a fix |
| `template/` | Files `install.sh` copies into a repo: workflow stubs that call the above, `scripts/check.sh` (the gate), CI, agent settings, the `tdd` and `before-done` skills, the ticket template |
| `install.sh` | Copies `template/` into a repo without overwriting anything, then prints the setup steps (`--stack go\|python\|node`, `--local`) |
| `local/` | The local runner: `run.sh` (tickets to PRs), `live.sh` (key-using tests after review), the container image |
| `stacks/` | The Python and Node gates (`scripts/check.sh`); Go's is in `template/` |

## Install in a repo

```bash
./install.sh /path/to/repo
```

Add `--hook` to also install a git pre-push hook that runs `scripts/check.sh` before every push
(skip it once with `git push --no-verify`).

Then follow the steps it prints: tune `scripts/check.sh`, describe the repo in `AGENTS.md`, add the
secrets, protect `main`.

## Run a ticket

1. Copy `backlog/TEMPLATE.md` to `backlog/T-NNN-short-name.md`, fill it in, set `status: ready`, merge it.
2. Actions tab, **Ticket to PR**, give the ticket path and pick the agent. Or:
   `gh workflow run ticket.yml -f ticket=backlog/T-NNN-short-name.md -f agent=claude`

## Update a repo to the latest kit

The workflows update by themselves through `@v1`. The copied files that every repo shares (the
standards, the `tdd` and `before-done` skills, the ticket template) update with:

```bash
./install.sh --update /path/to/repo
```

It never touches the files a repo tunes for itself (`scripts/check.sh`, `.golangci.yml`, `AGENTS.md`);
it lists them if they differ from the template, for you to compare.

## Check locally before pushing

- In a repo: `git fetch origin && ./scripts/check.sh` runs the same gate as CI. `SKIP_INTEGRATION=1` skips integration tests for a quick pass.
- In this kit: `actionlint` checks every workflow; CI runs it too.

## Changing the kit

Repos call the workflows at `@v1`. Try a change on `ljammula/ticket-to-pr-sandbox` first, then move the tag:
`git tag -f v1 && git push -f origin v1`.

## Limits

- The repo's own review is the last gate. The agent's PR can be wrong; the gate and review catch a lot, not everything.
- On Actions, Go only: the runner setup assumes Go and golangci-lint. Python and Node run locally.
- Workflows in a company org cannot call this personal repo; fork it into the org.
