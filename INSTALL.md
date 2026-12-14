# Install ticket-to-pr in a repo

Hand it to your coding agent, or follow it yourself:

> Install ticket-to-pr on `<path to repo>` by following https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Open a PR
> with the result; do not merge it.

The steps below are written so an agent can follow them as they are.

## 0. Before you start

- The repo is a git checkout whose default branch is clean, and you can push a branch to it.
- Local runner (any stack, on a Mac): Homebrew. Step 1 installs the rest (colima, docker,
  docker-compose, jq, gh, and the runner's colima VM `ticket-to-pr`), skipping what is there.
  Installing and `--gate-only` need no agent sign-in. Running tickets does: see
  [`local/README.md`](local/README.md). Signing in is a person's job; an agent never handles tokens.
- GitHub Actions instead (Go or Python): see step 6.

## 1. Copy the kit

```bash
cd <repo> && git switch -c chore/ticket-to-pr-kit
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
# --stack go|python|node if it guesses wrong; --review (step 6b)
```

`get.sh` puts the kit in `~/.ticket-to-pr` (`TICKET_TO_PR_HOME` to move it) or fast-forwards it,
then runs `install.sh` on the current folder. With the kit already there,
`~/.ticket-to-pr/install.sh --local .` does the same copy.

It never overwrites a file that exists, and it prints what it added. It adds `scripts/check.sh`
(the gate), `AGENTS.md` and `CLAUDE.md`, `docs/engineering-standards.md`, the `tdd` and
`before-done` skills under `.claude/`, and `backlog/` with the ticket template.

## 2. Make the gate the repo's real gate

`scripts/check.sh` is the one check every ticket must pass, in a container with no keys.

- **The repo already has a full check** (`make verify`, `make check`, a CI job that runs lint and
  tests): replace the kit's `check.sh` body with a call to it, then add the dependency audit for the
  stack (`pip-audit`, `govulncheck`, `npm audit`). Do not lower or duplicate the repo's own checks.
  Example: agent-approval-gate's `check.sh` runs `make verify` with Postgres, then `pip-audit`.
- **It has none**: keep the kit's `check.sh` and point its `cd` at the code. For Go, set
  `COVERAGE_MIN` to today's coverage.
- **Tests need a database or broker**: add `.ticket-to-pr/compose.yml` with those services and no
  secrets. The runner starts it and the box reaches each service by its compose name (`db:5432`),
  not `localhost`. Set the tests' env vars in `check.sh` when that name resolves, and fall back to
  the repo's own way on a laptop. agent-approval-gate's, for example:
  ```bash
  if [ -n "${AAG_TEST_DATABASE_URL:-}" ]; then make verify
  elif command -v getent >/dev/null && getent hosts db >/dev/null; then   # in the runner's box
    AAG_TEST_DATABASE_URL='postgres://aag:aag@db:5432/aag?sslmode=disable' make verify
  else make verify-db; fi                                                  # a laptop with Docker
  ```
  The box has `psql` and the Postgres client tools. For another system tool, build your own image
  `FROM ticket-to-pr-agent:2` and point `TP_IMAGE` at it (see `local/README.md`).
- **Big repo** (a large test suite, a broker such as Kafka): measure it with `--gate-only`; if it
  is killed for memory (exit 137), put the size it needs in `.ticket-to-pr/memory`, such as `6g`.
  The runner grows its VM to fit.
- **Tests need real keys** (live model calls, paid APIs): leave them out of `check.sh`. Put them
  in `scripts/check-live.sh` and the key names in `.ticket-to-pr/secrets`; they run only through
  `local/live.sh` after a person has reviewed the PR.
- **Risky paths** (optional): list in `.ticket-to-pr/plan-paths` the paths where a wrong approach
  is costly (schema, migrations, protos, money, auth), one glob per line. A ticket whose plan
  touches one waits in a draft PR for your `plan-approved` label before any code is written.

## 3. Prove the gate in the box

```bash
~/.ticket-to-pr/local/run.sh --gate-only <repo>
```

It runs `check.sh` on the working tree exactly as a ticket's gate runs. Repeat until it prints
`GATE PASSED`. If main itself is red, do not hide it. A new advisory in an existing dependency is
the usual cause: bump that dependency in this same kit PR. Anything bigger becomes the repo's first
ticket ("make the gate pass on main").

## 4. Describe the repo in `AGENTS.md`

Above the kit's block (between `ticket-to-pr:begin` and `:end`; never edit inside it), write:
what the repo does in two or three sentences, the layout (folder to concept), the rules that
travel with the code (boundaries, generated files, naming), and the commands. Read the README,
any design or plan docs and the Makefile first; link to them rather than copying them.

Protected paths: the agent may not change `scripts/`, `Makefile`, `AGENTS.md`, lint settings and
the kit's files, because the gate runs them. Code that lives under `scripts/` is therefore out of a
ticket's reach; the owner changes it by hand.

## 5. Open the PR and protect main

- Commit, push, open a PR titled `chore: ticket-to-pr kit`. The PR body says what `check.sh` runs
  and that it passed in the box.
- A person merges it.
- Protect `main`: require a PR and the repo's CI check, and branches up to date. Keep any
  protection already there.

## 6. GitHub Actions instead of the local runner (Go and Python repos)

Run `install.sh` without `--local`, then follow what it prints: Actions on, the Claude GitHub
App, the secrets `CLAUDE_CODE_OAUTH_TOKEN` and `TICKET_BOT_TOKEN` (a person sets them with
`gh secret set` in their own terminal), and protection requiring `gate` and `secret-scan`. For
Codex, also `CODEX_AUTH_JSON` (`gh secret set CODEX_AUTH_JSON -R <owner>/<repo> < ~/.codex/auth.json`;
set it again when `codex login` refreshes) or `OPENAI_API_KEY`.

The same `claude setup-token` token also signs the local runner in: save it once with
`security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w`.

For Copilot on Actions, add the secret `COPILOT_GITHUB_TOKEN`: a fine-grained token with only the
**Copilot Requests** account permission and Repository access "Public repositories" (steps at the
top of `local/agents/copilot.sh`). A token that can see private repos is refused. Planning runs on
the local runner only for now.

## 6b. Pick the reviewer

`install.sh` asks who reviews PRs (`claude`, `copilot`, `codex`, `none`, or several); an agent
passes `--review` or gets the default (`claude`, or `none` with `--local`). Every reviewer applies
the Code Review Rules in the kit's block of `AGENTS.md`. Only `claude` adds a workflow; for
Copilot or Codex, the person turns on automatic review in that tool's settings, as `install.sh`
prints. See the README's [Pick the reviewer](README.md#pick-the-reviewer).

## 7. Put it on the board (optional)

To see tickets by status, add the repo to a GitHub Project
(`gh project link <number> --owner <owner> --repo <owner>/<repo>`), open one issue per ticket, and
put `Closes #<issue>` in the ticket; the runner copies it into the PR. The project's built-in workflows then move the cards: a linked PR
sets In Progress, and a merge sets Done.

## When a mistake repeats

When the same problem shows up in two PRs, fix the system, not the PR: a lint rule, a check in
`scripts/check.sh`, or a rule in `AGENTS.md`. Name the PR that caused it next to the rule, so a
rule nobody needs any more can be found and removed. Anything a tool can catch, let the tool catch.

## Is my repo healthy?

Two commands; together they are the kit's doctor. Neither changes anything.

```bash
~/.ticket-to-pr/install.sh --update --check <repo>   # kit files current? exit 1 if stale
~/.ticket-to-pr/local/run.sh --gate-only <repo>      # gate passes in the box, services up?
```

- `stale` or `missing`: run `install.sh --update <repo>`, review the diff, open a PR.
- `differs` on `check.sh`, `.golangci.yml` or `.claude/settings.json`: those are tuned per repo, so
  this is only a prompt to compare with the kit's template when the kit has changed.
- `GATE FAILED`: the log path it prints says why. A red main is the repo's first ticket.
- Docker, the colima VM or an agent sign-in missing: `run.sh` stops and names the fix.

## Check before you call it done

- `local/run.sh --gate-only <repo>` printed `GATE PASSED` on the branch you are opening.
- No secret is in any file you added, and `check.sh` reads none.
- `AGENTS.md` describes this repo, not a template.
- You merged nothing yourself unless the owner said to.
