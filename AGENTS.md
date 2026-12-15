# ticket-to-pr: notes for agents

This repo is a kit: it turns a markdown ticket into a PR on *another* repo. Work out which job
you have before you read further.

## Job 1: install the kit in a repo

Follow [`INSTALL.md`](INSTALL.md) step by step; it is written for you. Open a PR on the target
repo and do not merge it. Never handle tokens: signing in (`claude setup-token`, `codex login`,
`gh secret set`, `security add-generic-password`) is the person's job, in their own terminal.

## Job 2: change the kit itself

### Layout

| Path | What it is | Used by |
|---|---|---|
| `.github/workflows/ticket.yml`, `review.yml`, `fix.yml` | Reusable workflows: ticket to PR, Claude review, `@claude` fixes | repos on Actions, through `@v2` |
| `template/` | What `install.sh` copies into every repo: workflow stubs, skills, standards, ticket template | `install.sh` |
| `stacks/<stack>/check.sh` | The gate per stack (`go`, `python`, `node`), copied to the repo's `scripts/check.sh` | `install.sh --stack` |
| `stacks/make/check.sh` | The gate for a repo with a Makefile: its make targets, then the stack's audit | `install.sh --make` |
| `skills/ticket-to-pr/SKILL.md` | The skill an agent in a person's terminal uses to start runs and report them, never doing the work itself | `get.sh --local` links it |
| `get.sh` | The one-command install: fetches the kit to `~/.ticket-to-pr`, with `--local` on a Mac brews the runner's tools and makes its VM, then runs `install.sh` on the current folder | `curl … \| bash` |
| `install.sh` | Install (`--local`, `--stack`), refresh (`--update`), health check (`--update --check`) | people and agents |
| `local/run.sh`, `local/live.sh`, `local/lib/`, `local/agents/` | The local runner (the Mac is the main runner) | `run.sh` |
| `local/lib/prbody.sh` | PR bodies: the runner's parts, poured into the repo's PR template when it has one | `run.sh` |
| `local/lib/kit.sh` | The local kit: a repo's ignored `.ticket-to-pr/kit/`, copied into each clone and kept out of the commit | `run.sh` |
| `local/lib/gomod.sh` | Private Go modules: this Mac downloads what the default branch's `go.mod` needs and a box loads it into the box's cache; no credential enters a box | `run.sh` |
| `local/lib/doctor.sh` | `ticket-to-pr doctor`: read-only checks of the Mac and the repo, each with its fix | `run.sh` |
| `tests/local.sh`, `tests/install.sh` | Offline tests of the runner's functions and of install.sh's gate choice | `lint.yml`, you |
| `examples/<name>/` | Tiny example repos, one per shape the kit must handle, each with an `expect` file | `tests/examples.sh` |
| `tests/examples.sh` | Installs the kit into a copy of each example, checks `expect`, runs the gate (`--box`: in the runner's container) | `lint.yml`, you |
| `local/agents/<name>.sh` | One file per agent; the contract is in `local/agents/README.md` | `run.sh --agent` |
| `local/Dockerfile` | The box image; changing it needs `run.sh --rebuild` on every Mac | `run.sh` |

### Rules

- Repos call the workflows at `@v2`; `v1` is frozen. A change reaches every repo when the `v2`
  tag moves, so nothing moves `v2` without the proof below.
- The guard patterns (protected paths, test files, skip markers) exist twice: `local/lib/guard.sh`
  and `env:` in `.github/workflows/ticket.yml`. Change both together.
- An agent never gets a GitHub token or a key: on Actions the agent and gate jobs have none and
  only `publish` holds `TICKET_BOT_TOKEN`; locally the box holds only the agent's own sign-in.
  Keep it that way.
- Keep the kit small. Before adding a feature, check whether the agent, the repo's own gate or
  GitHub already does it.
- The review rules live in `template/AGENTS-ticket-section.md` (Code Review Rules; Copilot, Codex
  and Claude all read them from a repo's AGENTS.md). `review.yml` keeps a fallback copy for repos
  with an older block: change both together.
- Docs change in the same PR as the behaviour: `README.md`, `INSTALL.md`,
  `local/README.md`, `install.sh`'s printed next steps.

### Check a change

```bash
actionlint .github/workflows/*.yml template/.github/workflows/*.yml
bash -n get.sh install.sh local/*.sh stacks/*/check.sh tests/*.sh
shellcheck -x get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh stacks/*/check.sh tests/*.sh
bash tests/local.sh && bash tests/install.sh   # offline: no docker, no agent
bash tests/examples.sh   # each example: install, expect, gate (needs go and uv; --no-gate skips the gate)
```

CI runs the same (`lint.yml`).

A change that touches how the kit reads a repo (install, the gate, the runner's checks) gets an
example when no example has that shape yet: add `examples/<name>/` with the repo's files, a
README saying which shape it covers, and an `expect` file (keys in `tests/examples.sh`). Keep
examples tiny and free of third-party dependencies, so the gate's audit does not go stale. Then prove it on a sandbox before release:

- Local runner: `local/run.sh --agent <agent> --no-pr <sandbox clone> <ticket.md>`, on
  `ljammula/ticket-to-pr-sandbox` (Go) and `ljammula/ticket-to-pr-sandbox-py` (Python).
- Actions: push your kit branch; on a sandbox trial branch, point the stub at it
  (`ticket.yml@<branch>` and `kit-ref: <branch>`), add a `status: ready` ticket, then
  `gh workflow run ticket.yml --ref <trial branch> -f ticket=... -f agent=...`. Close the trial
  PRs and delete the trial branch afterwards.

### Release

Merge the PR (squash), then `git tag -f v2 && git push -f origin v2`. Repos whose stub lacks a new
input need it added by hand; `install.sh --update --check <repo>` tells you which.

## Writing

Commits: `<emoji> [type] scope: subject` plus short bullets (✨ feat, 🐛 fix, 📝 docs, 🔧 chore,
♻️ refactor). Plain words, short sentences.
