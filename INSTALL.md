# Install ticket-to-pr in a repo

Follow these steps yourself, or hand them to your coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

The steps are written so an agent can follow them exactly.

**Local or committed.** With `--local`, the kit is *local* by default. Its files go in the repo's
`.ticket-to-pr/kit/`, which git ignores through `.git/info/exclude`:
- every path below (`scripts/check.sh`, `AGENTS.md`, …) is then inside that folder;
- there is no branch and no install PR;
- `.gitignore` is not touched, and the pre-push hook is skipped.

Add `--commit` to put the files in the repo instead, to merge and share with the team. That's the
layout this guide describes, and GitHub Actions always uses it. A repo that already has a
committed kit keeps it.

## Before you start

- The repo is a git checkout, its default branch is clean, and you can push a branch to it.
- Pick where tickets run:
  - **On a Mac** (Go, Python or Node). You need [Homebrew](https://brew.sh); step 1 installs the rest.
  - **On GitHub Actions** (Go or Python). Also do step 6.
- Installing needs no agent sign-in. Running tickets does (see the
  [README](README.md#sign-in-an-agent-once-per-mac)). Signing in is a person's job: an agent never
  handles tokens.

## 1. Add the kit

```bash
cd <repo>
git switch -c chore/ticket-to-pr-kit
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

For GitHub Actions, leave out `--local`. Useful options:

- `--stack go|python|node` if it detects the wrong stack.
- `--review claude|copilot|codex|none` picks who reviews PRs (step 5). A person at a terminal is
  asked; an agent gets the default.
- `--hook` adds a git pre-push hook that runs the gate.
- `--commit` (with `--local`) puts the kit in the repo, to commit and share, instead of a local kit.

What it does:

- Puts the kit in `~/.ticket-to-pr`, or updates it. Set `TICKET_TO_PR_HOME` to use another folder.
- With `--local` on a Mac: installs colima, docker, docker-compose, jq and gh if they are missing,
  and creates the runner's VM (`colima start ticket-to-pr`). It also adds the command
  `ticket-to-pr`, and links the `ticket-to-pr` skill into `~/.claude/skills`, `~/.codex/skills`
  and `~/.copilot/skills` for the agents that are there (never replacing a folder of that name).
- Adds these files to the repo, without overwriting any that exist: `scripts/check.sh` (the gate),
  `AGENTS.md`, `CLAUDE.md` (when Claude is in use: on Actions, or as the reviewer), `docs/engineering-standards.md`
  (in `doc/` when the repo keeps its docs there; `--docs <dir>` picks another folder, and every kit file names it), the `tdd` and `before-done` skills
  under `.claude/`, `backlog/` with the ticket template, and a few `.gitignore` lines (scratch files,
  and `backlog/plans/`, where plans stay out of every commit).

If the kit is already in `~/.ticket-to-pr`, `~/.ticket-to-pr/install.sh --local .` does the same.

## 2. Make `scripts/check.sh` the repo's real gate

Every ticket must pass `scripts/check.sh` before its PR opens. It runs in a container with no keys.
Do whichever of these apply:

- **The repo has a Makefile:** `install.sh` already made `check.sh` run its targets. It picks
  `check` (or `lint`) and `test`, or `verify` or `ci` when none of those exist, then the stack's
  dependency audit. It prints the targets it picked (`gate      make check test, …`). Read the
  Makefile: if those are not the full lint and unit tests, change `MAKE_TARGETS` in `check.sh`, or
  rerun with `--make "<targets>"`. `--make none` keeps the kit's own gate instead. A target that
  starts containers (`docker compose up`) cannot run in the box: give it services (below) or leave
  it out.
- **The repo has a full check elsewhere** (a CI job that lints and tests): replace the body of
  `check.sh` with the same commands. Then add the dependency audit for the stack: `govulncheck`,
  `pip-audit` or `npm audit`. Don't weaken or duplicate the repo's checks.
- **The repo has no check:** keep the kit's `check.sh` and point its `cd` at the code. For Go, set
  `COVERAGE_MIN` to today's coverage.
- **Tests need a database or broker:** add `.ticket-to-pr/compose.yml` with those services and no
  secrets. The runner starts them, and the container reaches each one by its service name (such as
  `db:5432`), not `localhost`. In `check.sh`, use those names when they resolve, and fall back to
  the repo's own setup on a laptop:

  ```bash
  if command -v getent >/dev/null && getent hosts db >/dev/null; then   # inside the runner
    TEST_DATABASE_URL='postgres://app:app@db:5432/app?sslmode=disable' make verify
  else
    make verify-db                                                     # a laptop with Docker
  fi
  ```

  The container has `psql` and the Postgres client tools. For other system tools, build an image
  `FROM ticket-to-pr-agent:4` and set `TP_IMAGE` to it.
- **Tests need real keys** (live model calls, paid APIs): keep them out of `check.sh`. Put them in
  `scripts/check-live.sh`, and the key names in `.ticket-to-pr/secrets`. They run only through
  `local/live.sh`, after a person has reviewed the PR.
- **The repo is big** (a large test suite, or a broker such as Kafka): if step 3 fails with exit
  137 (out of memory), put the memory it needs in `.ticket-to-pr/memory`, such as `6g`. The runner
  grows its VM to fit.
- **Some paths are risky to change** (schema, migrations, protos, money, auth): list them in
  `.ticket-to-pr/plan-paths`, one glob per line. Every plan waits for your review by default; these
  paths make a `plan: auto` ticket wait too.

## 3. Prove the gate passes

```bash
~/.ticket-to-pr/local/run.sh --gate-only .
```

This runs `check.sh` exactly as a ticket's gate does. Repeat until it prints `GATE PASSED`.

If it fails on the default branch as it is, don't hide the failure. The usual cause is a new
security advisory in a dependency: bump that dependency in this same PR. Anything bigger becomes
the repo's first ticket: "make the gate pass on main".

## 4. Describe the repo in `AGENTS.md`

Write this above the kit's block. Never edit between `ticket-to-pr:begin` and `ticket-to-pr:end`.

- What the repo does, in two or three sentences.
- The layout: which folder holds what.
- Rules that come with the code: boundaries, generated files, naming.
- The commands to build, test and run it.

Read the README, any design docs and the Makefile first. Link to them instead of copying them.

The agent can't change `scripts/`, `Makefile`, `AGENTS.md`, lint settings or the kit's files,
because the gate depends on them. That means code under `scripts/` is out of reach for tickets:
the owner changes it by hand.

## 5. Pick the reviewer

Every reviewer applies the Code Review Rules in the kit's block of `AGENTS.md`. Only `claude` adds
a workflow file. For Copilot or Codex, a person turns on automatic review in that tool's settings;
the install prints how. Details: [Pick the reviewer](README.md#pick-the-reviewer).

## 6. GitHub Actions only: secrets and settings

Skip this step if tickets run on a Mac. Otherwise, follow what the install printed:

1. Turn on Actions, and install the [Claude GitHub App](https://github.com/apps/claude).
2. A person sets the secrets in their own terminal, with `gh secret set NAME -R <owner>/<repo>`:

   | Secret | When | Value |
   |---|---|---|
   | `CLAUDE_CODE_OAUTH_TOKEN` | always | from `claude setup-token` |
   | `TICKET_BOT_TOKEN` | always | a token that can push and open PRs on this repo |
   | `CODEX_AUTH_JSON` or `OPENAI_API_KEY` | for Codex | `gh secret set CODEX_AUTH_JSON -R <owner>/<repo> < ~/.codex/auth.json`; set it again after `codex login` refreshes |
   | `COPILOT_GITHUB_TOKEN` | for Copilot | a fine-grained token with only **Copilot Requests**, repository access "Public repositories" (steps at the top of `local/agents/copilot.sh`) |

3. Require the checks `gate` and `secret-scan` in branch protection (step 7).

Planning runs on the Mac only, not on Actions.

## 7. Open the PR and protect main

1. Commit, push, and open a PR titled `chore: ticket-to-pr kit`. In the body, say what `check.sh`
   runs and that it passed in step 3.
2. A person merges it.
3. Protect `main`: require a PR, the repo's CI check, and branches up to date. Keep any protection
   that is already there.

## 8. Optional: a project board

To see tickets by status, link the repo to a GitHub Project:

```bash
gh project link <number> --owner <owner> --repo <owner>/<repo>
```

Open one issue per ticket and put `Closes #<issue>` in the ticket. The runner copies it into the
PR, so the board moves the card to In Progress when the PR opens and to Done when it merges.

## Before you call it done

- `run.sh --gate-only` printed `GATE PASSED` on the branch you are opening.
- No file you added contains a secret, and `check.sh` reads none.
- `AGENTS.md` describes this repo, not the template.
- You merged nothing yourself, unless the owner said to.

## Later: is the repo healthy?

Two commands. Neither changes anything.

```bash
~/.ticket-to-pr/install.sh --update --check <repo>   # are the kit's files current? (exit 1 if not)
~/.ticket-to-pr/local/run.sh --gate-only <repo>      # does the gate pass, with its services?
```

| It says | Do this |
|---|---|
| `stale` or `missing` | Run `install.sh --update <repo>`, review the diff, open a PR. |
| `differs` on `check.sh`, `.golangci.yml` or `.claude/settings.json` | Nothing required: the repo tunes these. Compare with the kit's template if the kit changed. |
| `GATE FAILED` | Read the log it names. A failing main is the repo's first ticket. |
| Docker, the VM or a sign-in is missing | `run.sh` stops and says what to run. |

## When a mistake repeats

When the same problem shows up in two PRs, fix the system instead of the PR: a lint rule, a check
in `scripts/check.sh`, or a rule in `AGENTS.md`. Note the PR that caused it next to the rule, so
the rule can be found and removed once nobody needs it. If a tool can catch it, let the tool do it.
