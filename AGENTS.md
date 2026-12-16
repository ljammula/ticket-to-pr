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
| `stacks/<stack>/check.sh` | The gate per stack (`go`, `python`, `node`), copied to the repo's `scripts/check.sh`; `stacks/make/` is the gate for a repo with a Makefile: its make targets, then the stack's audit | `install.sh --stack`, `--make` |
| `skills/ticket-to-pr/SKILL.md` | The skill an agent in a person's terminal uses to start runs and report them; it never does the work | `get.sh --local` links it |
| `get.sh` | One-command install: fetches the kit to `~/.ticket-to-pr`; with `--local` on a Mac brews the runner's tools, makes its VM, then runs `install.sh` on the current folder | `curl ... \| bash` |
| `install.sh` | Install (`--local`, `--commit`, `--stack`), refresh (`--update`), health check (`--update --check`), removal (`--uninstall`) | people and agents |
| `local/run.sh`, `local/live.sh` | The local runner (the Mac is the main runner) and tests that need keys; `local/vendor/rpi/` is HumanLayer's [rpi](https://github.com/humanlayer/skills) skill (MIT, pinned in `SOURCE`), which the agent plans with | people |
| `local/lib/box.sh`, `guard.sh`, `kit.sh`, `prbody.sh`, `doctor.sh` | The container and its settings; what a change may not do; the local kit (the repo's ignored `.ticket-to-pr/kit/`, copied into each clone, kept out of the commit); PR bodies poured into the repo's PR template; `ticket-to-pr doctor` | `run.sh` |
| `local/lib/plan.sh` | Planning: when a ticket gets a plan, where it waits, the coworker's draft PR | `run.sh` |
| `local/lib/gomod.sh` | Private Go modules: the Mac downloads what the default branch's `go.mod` needs and the container loads it into its cache; no credential enters the container | `run.sh` |
| `local/agents/<name>.sh` | One file per agent; the contract is in [`local/agents/README.md`](local/agents/README.md) | `run.sh --agent` |
| `local/Dockerfile` | The container image; changing it needs `run.sh --rebuild` on every Mac | `run.sh` |
| `tests/local.sh`, `tests/install.sh` | Offline tests of the runner's functions and of install.sh's gate choice | `lint.yml`, you |
| `tests/gates.sh` | The guard's refusals and warnings and red on base, on throwaway repos (`--live`: red on base in the container) | `lint.yml`, you |
| `local/egress/egress.py`, `local/lib/egress.sh`, `tests/egress.py`, `tests/egress-live.sh` | The network lock: the allowlist proxy, its per-phase lists and log; offline host-rule tests; live escape tests | `run.sh`, `lint.yml`, you |
| `local/lib/redbase.sh` | Red on base: the change's tests must fail on the base commit | `run.sh` |
| `eval/` | Factory against a bare agent on tasks mined from a repo's history, scored on the commit's hidden tests | you |
| `examples/<name>/`, `tests/examples.sh` | Tiny example repos, one per shape the kit must handle, each with an `expect` file; the test installs the kit into a copy of each, checks `expect`, runs the gate (`--box`: in the runner's container) | `lint.yml`, you |

### Rules

- Repos call the workflows at `@v2`; `v1` is frozen. A change reaches every repo when the `v2`
  tag moves, so nothing moves `v2` without the proof below.
- The guard patterns (protected paths, test files, skip markers, pytest hooks and plugins,
  `importorskip`) exist twice: `local/lib/guard.sh` and `env:` in `.github/workflows/ticket.yml`;
  `tests/install.sh` checks they match. Change both together. Both guards refuse protected paths,
  deleted tests, skip markers, pytest hooks that change outcomes or collection, pytest plugins
  (`pytest11`, `pytest_plugins`), `importorskip` outside a new test file, and gitlinks. Only the
  local guard also refuses `.gitattributes`, `.gitmodules`, new symlinks, runner settings that drop
  tests, build constraints on Go tests and an existing test made to return first, and prints
  `guard_warnings` (changed test lines, hooks, runner config, lockfiles); the Actions guard does not.
- An agent never gets a GitHub token or a key: on Actions the agent and gate jobs have none and
  only `publish` holds `TICKET_BOT_TOKEN`; locally the container holds only the agent's own sign-in.
  Keep it that way.
- Keep the kit small. Before adding a feature, check whether the agent, the repo's own gate or
  GitHub already does it.
- The review rules live in `template/AGENTS-ticket-section.md` (Code Review Rules; Copilot, Codex
  and Claude all read them from a repo's AGENTS.md). `review.yml` keeps a fallback copy for repos
  with an older block: change both together.
- Docs change in the same PR as the behaviour: `README.md`, `INSTALL.md`, `local/README.md`,
  `local/agents/README.md`, `template/backlog/README.md`, `install.sh`'s printed next steps.

### Check a change

```bash
actionlint .github/workflows/*.yml template/.github/workflows/*.yml
bash -n get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh eval/*.sh stacks/*/check.sh tests/*.sh
shellcheck -x get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh eval/*.sh stacks/*/check.sh tests/*.sh
bash tests/local.sh && bash tests/install.sh && bash tests/gates.sh   # offline: no docker, no agent
python3 tests/egress.py                        # the egress proxy's host rules, offline
bash tests/egress-live.sh                      # the network lock, live: needs docker and the image
bash tests/examples.sh   # each example: install, expect, gate (needs go and uv; --no-gate skips the gate)
```

CI runs the same (`lint.yml`).

A change that touches how the kit reads a repo (install, the gate, the runner's checks) gets an
example when none has that shape yet: `examples/<name>/` with the repo's files, a README naming
the shape, and an `expect` file (keys in `tests/examples.sh`). Keep examples tiny and free of
third-party dependencies, so the gate's audit does not go stale. Then prove it on a sandbox before release:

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
