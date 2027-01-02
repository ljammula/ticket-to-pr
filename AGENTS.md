# ticket-to-pr: notes for agents

This repo is a kit: it turns a markdown ticket into a PR on *another* repo. Work out which job
you have before you read further.

## Job 1: install the kit in a repo

Follow [`INSTALL.md`](INSTALL.md) step by step; it is written for you. Open a PR on the target
repo and do not merge it. Never handle tokens: signing in (`claude setup-token`, `codex login`,
`ticket-to-pr login`, `gh secret set`, `security add-generic-password`) is the person's job, in their own terminal.

## Job 2: change the kit itself

### Claim it first

Sessions on several machines work here at once. Before you start on something, run `scripts/claim/claim.sh 218` (an
issue, `T-132`, or a title in quotes); before the runner too: `scripts/claim/claim.sh T-132 && ticket-to-pr T-132`.
Any exit but 0: do not start it. Work on the branch it names and push after every commit. Bring `main` in with a merge;
never amend, rebase or force-push what is pushed. A push is refused: `scripts/claim/claim.sh --list`; if your claim id is
gone, the claim was released: stop, do not pull. When the work is merged or given up: `scripts/claim/claim.sh --release 218`.
Release a claim that is not yours only when it says MERGED or the repo's owner tells you to. All of it is public: no
machine names, home paths or personal details. An agent that the runner started, or that was asked on a PR, skips this.

### Where things are

Each script's header says what it does. Commands: [`local/README.md`](local/README.md). How it works: `docs/`
(`settings`, `checks`, `gate`, `safety`, `rules-and-skills`, `github-actions`). Agent plug-ins: [`local/agents/README.md`](local/agents/README.md). Evals: [`eval/README.md`](eval/README.md).

### Rules

- Repos call the workflows at `@v2`; `v1` is frozen. A change reaches every repo when the `v2`
  tag moves, so nothing moves `v2` without the proof below. Releasing is
  [`docs/release.md`](docs/release.md): never start it unless the owner asks.
- There is one guard, `local/lib/guard.sh`: the local runner and `ticket.yml`'s gate job both use it.
  What it refuses and what it names on the PR: [`docs/safety.md`](docs/safety.md#what-the-guard-refuses-and-names);
  change that list with it.
- An agent never gets a GitHub token or a key. On Actions the agent and gate jobs have none; only
  `publish` holds a token: a GitHub App's, minted per run for that repo alone (contents, pull requests,
  statuses) and revoked when the job ends; `TICKET_BOT_TOKEN` only where no app is set. Locally the
  container holds only the agent's own sign-in; `claude`'s and `codex`'s not even that (the login relay, `local/lib/relay.sh`).
- On Actions the agent runs as `tp-agent` behind the egress proxy, in its own copy of the checkout. Every agent step
  starts it through `tp-as-agent`, and the job's other steps take the change only as what that prints. Keep it that way.
- The reusable workflows pin every action by commit, its version beside it: move both together, after
  reading what changed. A stub passes a reusable workflow only the secrets it names. `fix.yml` uses no cache.
- The workflows in `template/.github/workflows/` run a ticket's code only on a PR that is ready for
  review: every `pull_request` job checks `github.event.pull_request.draft == false`, and no `push`
  trigger takes `ticket/**`.
- A new setting is one line in `CONFIG` (`local/lib/config.sh`) and a row in `docs/settings.md`.
  A settings file never takes one that can loosen the box.
- A change to `local/Dockerfile` bumps the image tag in `local/lib/box.sh`. Before merge, run
  `ticket-to-pr --gate-only` with the new image in each repo that uses the runner and list the results in the PR.
- A function holds at most 25 decision points (`tests/complexity.py` for shell, ruff for Python).
- swiftwren has the same two files as `scripts/claim/`: change both.
- The review rules live in `template/AGENTS-ticket-section.md` (Code Review Rules), with a
  fallback copy in `review.yml`: change both together.
- Keep the kit small. First check whether the agent, the repo's own gate or GitHub already does it.
- Docs change in the same PR as the behaviour: `ticket-to-pr --help` (the top of `local/run.sh`), `skills/ticket-to-pr/SKILL.md`,
  `README.md`, `INSTALL.md`, `local/README.md`, `docs/`, `local/agents/README.md`, `template/backlog/README.md`, `install.sh`'s next
  steps. Say each thing in one place and link to it. `tests/docs.py` checks links, options and settings.
- This file holds only what an agent can't find out alone, in at most 1,000 words (`tests/run-minors.sh`).

### Check a change

```bash
make check               # bash -n, shellcheck and every offline test
actionlint .github/workflows/*.yml template/.github/workflows/*.yml
bash tests/egress-live.sh                      # the network lock, live: needs docker and the image
bash tests/agents-live.sh                      # what each agent is told, with a stand-in model: the same needs
STACKS_WHERE=host bash tests/stacks.sh --live  # after a change to stacks/ (go, golangci-lint, node, uv)
bash tests/examples.sh   # each example: install, expect, gate (go, uv)
```

A new offline test goes in the Makefile (`lint.yml`'s Linux job runs `make check`) and in `lint.yml`'s macos job.

The scripts run with a Mac's bash 3.2 and BSD tools: no `case ... in x)` inside `$( )` (write `(x)` or use a function), no
`awk -v RS='\0'`, no GNU-only options.

A change to how the kit reads a repo (install, the gate, the runner's checks) needs an example of that shape: if none
has it, add a tiny `examples/<name>/` with no third-party dependencies, a README naming the shape and an `expect`
file. Then prove it on a sandbox before release:

- Local runner: `local/run.sh --agent <agent> --no-pr <sandbox clone> <ticket.md>`, on
  `ljammula/ticket-to-pr-sandbox` (Go) and `ljammula/ticket-to-pr-sandbox-py` (Python).
- Actions: push your kit branch; on a sandbox trial branch, point the stub at it
  (`ticket.yml@<branch>` and `kit-ref: <branch>`), add a `status: ready` ticket, then
  `gh workflow run ticket.yml --ref <trial branch> -f ticket=... -f agent=...`. Close the trial
  PRs and delete the trial branch afterwards.

## Writing

Commits: `<emoji> [type] scope: subject` plus short bullets (✨ feat, 🐛 fix, 📝 docs, 🔧 chore,
♻️ refactor). Plain words, short sentences.
