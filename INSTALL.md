# Install ticket-to-pr in a repo

Follow these steps yourself, or hand them to your coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

Signing in is a person's job: an agent never handles tokens. Installing needs no sign-in; running tickets does
([README](README.md#sign-in-an-agent-once-per-mac)).

**Local or committed kit.** `--local` puts the kit in `.ticket-to-pr/kit/`, ignored through `.git/info/exclude`:
every path below (`scripts/check.sh`, `AGENTS.md`, ...) is inside that folder, there is no branch or install PR
(skip step 7), `.gitignore` is untouched and the pre-push hook is skipped. `--local --commit`, and Actions, put
the files in the repo to merge and share; a repo that has a committed kit keeps it.

Needs a clean git checkout you can push a branch to, and a Mac with [Homebrew](https://brew.sh) (Go, Python,
Node) or Actions (Go, Python; also do step 6).

## 1. Add the kit

```bash
cd <repo>
git switch -c chore/ticket-to-pr-kit    # committed kit only
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

Leave out `--local` for Actions. Options: `--stack go|python|node` (if detected wrong);
`--make "<targets>"|none` (the gate runs these make targets, then the stack's audit; `none` keeps the kit's own gate);
`--review ...` (step 5; a terminal asks, an agent gets the default); `--docs <dir>` (where the standards go;
default: where they are, else `doc/` if the repo has it and no `docs/`, else `docs/`); `--hook` (a pre-push hook
running the gate, in the box when the runner is installed; `git push --no-verify` skips it); `--commit` (with `--local`: put the kit in the repo).

It never overwrites a file that exists. It:

- puts the kit in `~/.ticket-to-pr` (`TICKET_TO_PR_HOME` picks another folder), or updates it;
- with `--local` on a Mac: installs colima, docker, docker-compose, jq and gh if missing, creates the
  VM (`colima start ticket-to-pr`), adds the command `ticket-to-pr`, and links the `ticket-to-pr`
  skill into `~/.claude/skills`, `~/.codex/skills` and `~/.copilot/skills` for the agents present
  (never replacing a folder of that name);
- adds `scripts/check.sh` (the gate), `AGENTS.md`, `CLAUDE.md` (on Actions or with Claude as reviewer),
  `docs/engineering-standards.md`, the `tdd` and `before-done` skills in `.claude/`, `backlog/` with
  the ticket template, and `.gitignore` lines (scratch files, `backlog/plans/`).

## 2. Make `scripts/check.sh` the repo's real gate

Every ticket must pass `scripts/check.sh` before its PR opens. It runs in a container with no keys. The kit's
gate per stack:

| Stack | `check.sh` runs |
|---|---|
| Go | `go mod tidy`, gofmt, go vet, golangci-lint on new code, build, tests with race and coverage, govulncheck (advisory) |
| Python | uv, ruff on changed files, mypy if configured, pytest, pip-audit |
| Node | the repo's lint, typecheck, build and test scripts, then the package manager's audit |

| The repo | Do |
|---|---|
| has a Makefile | `check.sh` already runs `check` (or `lint`) and `test`, else `verify` or `ci`, then the stack's audit; the install prints them. If they are not the full lint and unit tests, edit `MAKE_TARGETS` or rerun with `--make "<targets>"`. A target that starts containers (`docker compose up`) cannot run in the container: give it services or leave it out. |
| has a full check elsewhere (a CI job) | Replace the body of `check.sh` with the same commands, then add the stack's audit (`govulncheck`, `pip-audit`, `npm audit`). Do not weaken or duplicate the repo's checks. |
| has no check | Keep the kit's `check.sh`; point its `cd` at the code. Go: set `COVERAGE_MIN` to today's coverage. |
| needs a database or broker | Add `.ticket-to-pr/compose.yml` with the services, no secrets. The container reaches each by service name (`db:5432`), not `localhost`. `ticket-to-pr doctor` warns when the repo has a compose file and the box none; a failed gate whose log shows refused connections says so. |
| reads service URLs or other settings from the environment | Put them in `.ticket-to-pr/env`, one `NAME=value` per line (docker's `--env-file`), no secrets: the agent and the gate get them. |
| needs real keys | Keep them out of `check.sh`. Put them in `scripts/check-live.sh` and the key names in `.ticket-to-pr/secrets`; they run only through [`live.sh`](local/README.md#tests-that-need-keys) after a person reviews the PR. |
| is big | If step 3 fails with exit 137 (out of memory), put the memory in `.ticket-to-pr/memory`, such as `6g`. |
| has risky paths (schema, migrations, protos, money, auth) | List them in `.ticket-to-pr/plan-paths`, one glob per line: a `plan: auto` ticket touching them waits for review. |

Where runs read `compose.yml` and `env` from: the default branch with a committed kit (an unmerged file
has no effect); with a local kit, your checkout's copy unless the default branch tracks the file. `ticket-to-pr
--gate-only` reads your working tree, so try a new file with it before you merge it. `ticket-to-pr doctor`
says which file it found and where runs read it from.

With services, use their names when they resolve, and the repo's own setup elsewhere:

```bash
if command -v getent >/dev/null && getent hosts db >/dev/null; then   # inside the runner
  TEST_DATABASE_URL='postgres://app:app@db:5432/app?sslmode=disable' make verify
else
  make verify-db                                                     # a laptop with Docker
fi
```

The container has `psql` and the Postgres client tools; for other system tools build an image `FROM
ticket-to-pr-agent:7` and set `TP_IMAGE`.

## 3. Prove the gate passes

Run `ticket-to-pr --gate-only` until it prints `GATE PASSED`. If it fails on the default branch as it is, do not
hide it: bump a dependency with a new advisory in this PR; anything bigger becomes the first ticket, "make the
gate pass on main".

## 4. Describe the repo in `AGENTS.md`

Write above the kit's block; never edit between `ticket-to-pr:begin` and `ticket-to-pr:end`. Give what the repo
does (2-3 sentences), the layout, the rules that come with the code (boundaries, generated files, naming) and
the build, test and run commands; link to the README and Makefile. The agent cannot change `scripts/`,
`Makefile`, `AGENTS.md`, lint settings or the kit's files (the gate depends on them): the owner changes
`scripts/` by hand.

## 5. Pick the reviewer

Every reviewer applies the Code Review Rules in the kit's block of `AGENTS.md`. `--review` takes one or several
(`copilot,codex`):

| `--review` | Who | Turn it on |
|---|---|---|
| `claude` (default on Actions) | Claude, every PR | Install the Claude GitHub App; secret `CLAUDE_CODE_OAUTH_TOKEN` |
| `copilot` | Copilot code review | Settings > Rules > Rulesets > "Automatically request Copilot code review" |
| `codex` | Codex code review | Connect the repo to Codex; turn on Automatic review |
| `none` (default with `--local`) | you | nothing |

Only `claude` adds a workflow (`.github/workflows/claude-review.yml`); to change later, add or delete it, or
flip the tool's setting.

## 6. GitHub Actions only: secrets and settings

Turn on Actions and install the [Claude GitHub App](https://github.com/apps/claude). A person sets secrets in
their own terminal with `gh secret set NAME -R <owner>/<repo>`:

| Secret | When | Value |
|---|---|---|
| `CLAUDE_CODE_OAUTH_TOKEN` | always | from `claude setup-token` |
| `TICKET_BOT_TOKEN` | always | a token that can push and open PRs on this repo |
| `CODEX_AUTH_JSON` or `OPENAI_API_KEY` | Codex | `gh secret set CODEX_AUTH_JSON -R <owner>/<repo> < ~/.codex/auth.json`; again after `codex login` refreshes |
| `COPILOT_GITHUB_TOKEN` | Copilot | fine-grained, only **Copilot Requests**, repository access "Public repositories" (steps: top of `local/agents/copilot.sh`). The GitHub App sign-in is for the local runner only: its tokens last 8 hours |

Require the checks `gate` and `secret-scan` in branch protection (step 7).

## 7. Open the PR and protect main (committed kit)

Commit, push and open a PR titled `chore: ticket-to-pr kit`; say what `check.sh` runs and that it passed in step
3. A person merges it. Then protect `main`: require a PR, the repo's CI check and up-to-date branches, keeping
existing protection.

Optional board: `gh project link <number> --owner <owner> --repo <owner>/<repo>`, one issue per ticket, `Closes
#<issue>` in the ticket. The PR carries it: the card moves to In Progress when the PR opens and to Done on
merge.

Done when: `GATE PASSED` on the branch you open; no file you added holds a secret and `check.sh` reads none;
`AGENTS.md` describes this repo; you merged nothing, unless the owner said to.

## Update and uninstall

```bash
ticket-to-pr doctor           # is this Mac and repo ready? each problem comes with its fix
ticket-to-pr update --check   # what is out of date?
ticket-to-pr update           # update the kit, then this repo's kit files
```

Only `update` changes anything. Without the command: `git -C ~/.ticket-to-pr pull`, then
`~/.ticket-to-pr/install.sh --update [--check] <repo>` (`--check` exits 1 if stale). It touches only shared
files (standards, skills, ticket template), never `scripts/check.sh` or `AGENTS.md`. For `stale` or `missing`:
run `update`, review the diff, open a PR. `differs` on `check.sh`, `.golangci.yml` or `.claude/settings.json`
needs nothing: the repo tunes those.

On Actions, workflows update through the `@v2` tag. A repo on `@v1` changes `@v1` to `@v2` in
`.github/workflows/ticket.yml` and copies the `agent` and `model` inputs from [the
template](template/.github/workflows/ticket.yml).

**Uninstall from a repo:** `ticket-to-pr uninstall --check`, then `ticket-to-pr uninstall` (or
`~/.ticket-to-pr/install.sh --uninstall [--check] <repo>`). It removes the unedited files the kit added, its
`AGENTS.md` block (and the file if only the stub is left), a one-line `CLAUDE.md`, its `.gitignore` lines and
pre-push hook. Edited files stay and are listed, as do tickets, plans and `.ticket-to-pr/` settings. Nothing is
committed: review the diff, open a PR.

**Uninstall from the Mac**, when no repo uses it (the brew tools stay):

```bash
docker rmi ticket-to-pr-agent:7 ticket-to-pr-agent:6 ticket-to-pr-agent:5 ticket-to-pr-agent:4 ticket-to-pr-agent:3 ticket-to-pr-agent:2; docker volume rm $(docker volume ls -q --filter name=tp-cache --filter name=tp-live-cache)
colima delete ticket-to-pr
rm -r ~/.cache/ticket-to-pr ~/.ticket-to-pr ~/.local/bin/ticket-to-pr   # runs, certificates, kit, command
rm -f ~/.claude/skills/ticket-to-pr ~/.codex/skills/ticket-to-pr ~/.copilot/skills/ticket-to-pr
security delete-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN   # once per saved key
```

When one mistake shows in two PRs, fix the system (a lint rule, a `check.sh` check, an `AGENTS.md` rule) and
note the PR that caused it, so the rule can be removed later.
