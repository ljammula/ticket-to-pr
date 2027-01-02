# Install ticket-to-pr in a repo

For a person, or for a coding agent told to do it. An agent does steps 1 to 5 and 7, and leaves every sign-in and secret to the person.

**Agents:**

- Run steps 1 and 3 outside your sandbox (ask for approval): they write to your home folder and use the network and Docker.
- Run them in the background, or with a timeout of at least 30 minutes: they build a VM and an image, and run the repo's tests. A command that was cut off is not a
  failed gate. Only `GATE PASSED` or `GATE FAILED` is a result.
- Add `--review none`, or the reviewer the person named, to the install command. Without it the install may wait for an answer.

Pick one:

| | Command | The kit's files |
|---|---|---|
| **Just me, this machine** | `--local` | in `.ticket-to-pr/kit/`, ignored by git. No PR. |
| **My team, each on their own machine** | `--local --commit` | in the repo, merged in a PR |
| **GitHub Actions** | no flag | in the repo, merged in a PR |

With `--local` alone, every kit path below (`scripts/check.sh`, `AGENTS.md`) is inside `.ticket-to-pr/kit/`, and you skip steps 6 and 7. With
`--local --commit` you skip only step 6.

**`--local` can still install into the repo:** it does when git already has a `scripts/check.sh` or the kit there. The output then has no line
`kit       .ticket-to-pr/kit/`. Make a branch and go on as for `--local --commit`.

You need a clean git checkout and a Mac with [Homebrew](https://brew.sh) or [Linux with these tools](local/README.md#on-linux). The
stacks are Go, Python and Node; on Actions, Go and Python.

## 1. Add the kit

```bash
cd <repo>
git switch -c chore/ticket-to-pr-kit    # only when the kit goes in the repo
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

For a team, end it with `--local --commit`. For Actions, leave out `--local`: `| bash`.

It never overwrites a file of yours. It puts the kit in `~/.ticket-to-pr`, and with `--local` it adds the command `ticket-to-pr`, installs
missing tools on a Mac, and links the `ticket-to-pr` skill into `~/.claude/skills`, `~/.codex/skills` and `~/.copilot/skills` for the
agents you have. In the repo it adds:

| File | For |
|---|---|
| `scripts/check.sh` | the gate: the checks every ticket must pass |
| `AGENTS.md`, `CLAUDE.md` | what agents are told about the repo |
| `docs/engineering-standards.md` | the standards a change is reviewed against |
| `.agents/skills/` | the `tdd` and `before-done` skills (`.claude/skills` links to it) |
| `backlog/` | tickets, with a template |
| `.ticket-to-pr/config` | settings, all commented out |

| Option | Use it when |
|---|---|
| `--stack go\|python\|node` | the stack is detected wrong |
| `--make "<targets>"` or `--make none` | you want the gate to run these make targets, or not your Makefile at all |
| `--review claude\|copilot\|codex\|none` | you want another PR reviewer (step 5) |
| `--docs <dir>` | the standards should go in another folder |
| `--hook` | the kit goes in the repo and you want a pre-push hook that runs the gate on the pushed commit ([details](docs/gate.md#the-pre-push-hook)) |

**Your own git.** On every machine that runs tickets or checks out their branches, run
`git config --global safe.bareRepository explicit`. Without it, a folder in a branch that looks like a git repository can run a program on your next
`git status`. The runner needs git 2.43 or later; 2.45 is better.

## 2. Make `scripts/check.sh` the repo's real gate

Every ticket must pass it before its PR opens, in a container with no keys. Find your repo's case:

| The repo | Do |
|---|---|
| has a Makefile | The gate runs `check` (or `lint`) and `test`, else `verify` or `ci`; the install prints which. If they are not the full lint and unit tests, edit `MAKE_TARGETS` in `check.sh`. A target that starts containers cannot run there, and one that needs the open network (`govulncheck`) hides the others: leave both out. |
| has a full check elsewhere (a CI job) | Replace the body of `check.sh` with the same commands, then the audit (`govulncheck`, `pip-audit`, `npm audit`). Don't weaken or repeat the repo's checks. |
| has no check | Keep the kit's gate and point its `cd` at the code. Go: set `COVERAGE_MIN` to today's coverage. |
| needs a database or broker | List the services in `.ticket-to-pr/compose.yml`, no secrets. The tests reach each by its name (`db:5432`), not `localhost`. [Rules](docs/safety.md#services). |
| reads settings from the environment | Put them in `.ticket-to-pr/env`, one `NAME=value` a line, no secrets. |
| needs real keys | Keep those tests out of `check.sh`. Put them in `scripts/check-live.sh` and the key names in `.ticket-to-pr/secrets`: [live.sh](docs/safety.md#tests-that-need-keys) runs them after you have read the PR. It needs both on the default branch, so not with a local kit. |
| needs a host that is not a package registry | Add it to `.ticket-to-pr/allow-hosts` ([format](docs/safety.md#the-network-lock)). |
| needs another system tool | The container has `psql`. For more, build an image `FROM ticket-to-pr-agent:9` and set `TP_IMAGE`. |
| is big | If step 3 fails with exit 137 (out of memory), set `TP_BOX_MEMORY=6g` in `.ticket-to-pr/config`. |
| has risky paths (schema, migrations, money, auth) | List them in `.ticket-to-pr/plan-paths`, one glob a line: a `plan: auto` ticket that touches them waits for you. |

Your agent, model and reviewer go in `.ticket-to-pr/config`, or in `~/.config/ticket-to-pr/config` for every repo: [settings](docs/settings.md).

With services, use their names when they resolve, and the repo's own setup elsewhere:

```bash
if command -v getent >/dev/null && getent hosts db >/dev/null; then   # inside the container
  TEST_DATABASE_URL='postgres://app:app@db:5432/app?sslmode=disable' make verify
else
  make verify-db                                                     # a laptop with Docker
fi
```

With the kit in the repo, runs read `compose.yml`, `env`, `allow-hosts` and `plan-paths` from the default branch, so merge them first. With a local kit they read your
checkout's, unless the default branch has them. `--gate-only` always reads your working tree.

**The repo's own checks.** For a rule like "amounts are never floats", don't edit the kit's `check.sh`: an edited gate gets no more updates.

- **Go and Python:** write `scripts/check-repo.sh`, which the gate runs as a step:

  ```bash
  #!/usr/bin/env bash
  cd "$(dirname "$0")/.." || exit 1
  ! grep -rnE --include='*.py' 'amount.*float' src | sed -E 's/^([^:]*:[0-9]+:).*/\1 use an int of cents, as in src\/money.py/' | grep .
  ```

  Print one line per violation: the file, the line, and what to write instead. The agent fixes from that line. Print no counts or times:
  the gate fails only on lines that the default branch's output lacks. Make it executable, and keep its helper files in `scripts/`.
- **Node:** the `lint` script. **A repo with a Makefile:** a target in `MAKE_TARGETS`.

What each check judges, stack by stack: [docs/gate.md](docs/gate.md).

## 3. Prove the gate passes

```bash
ticket-to-pr doctor                 # fix each ❌, but see below
ticket-to-pr --gate-only            # until it prints GATE PASSED
ticket-to-pr --gate-only --prove    # once: plants a failing test per language; none may say NOT CAUGHT
```

- **`command not found`:** add the `PATH` line that the install printed and open a new terminal, or run `~/.local/bin/ticket-to-pr`.
- **Actions only** (no `--local`): there is no such command. Run `./scripts/check.sh` until it passes.
- **Agents: leave these ❌ and report them.** An agent or `gh` that is not signed in is the person's job. "lacks the kit's files" goes away
  when the kit's PR is merged, which is also theirs.

- Read the `TP-NOTE` lines: they say what the gate did not judge.
- **`NOT CAUGHT`:** the gate passes with a failing test in the repo. Fix it before the first ticket. `not tried` says why.
- **It already fails on the default branch:** don't hide it. Bump a dependency in this PR, or make "make the gate pass on main" the first
  ticket, and run that one with `--no-base-gate`.
- **A flaky Go test:** fix it, or set it aside in [`.ticket-to-pr/flaky-tests`](docs/gate.md#flaky-go-tests).

## 4. Describe the repo in `AGENTS.md`

Above the kit's block, write what the repo does (2 or 3 sentences), the layout, its rules (boundaries, generated files, naming), and the
commands to build, test and run. Link to the README. Never edit between `ticket-to-pr:begin` and `ticket-to-pr:end`. If the repo has its
own `AGENTS.md` and you use a local kit, there is nothing to do: agents read the repo's first.

## 5. Pick the reviewer

`--review` takes one or several (`copilot,codex`). All use the Code Review Rules in `AGENTS.md`.

| `--review` | Turn it on |
|---|---|
| `claude` (default on Actions) | Install the Claude GitHub App and set the secret `CLAUDE_CODE_OAUTH_TOKEN`. To pick its model, give the job `with: { model: sonnet }` in `claude-review.yml`. |
| `copilot` | Settings > Rules > Rulesets > "Automatically request Copilot code review" |
| `codex` | Connect the repo to Codex and turn on Automatic review |
| `none` (default with `--local`) | nothing: you review |

`claude` is a workflow, so it needs the kit in the repo: with a local kit it does nothing.

To change it later, add or delete `.github/workflows/claude-review.yml`, or flip the tool's setting.

## 6. GitHub Actions only: secrets and settings

A person sets the agent's sign-in and the app that opens PRs: [docs/github-actions.md](docs/github-actions.md#secrets).

## 7. Open the PR and protect main (committed kit)

1. Commit, push and open a PR titled `chore: ticket-to-pr kit`. Say what `check.sh` runs and that it passed in step 3.
2. A person merges it, then protects `main`: require a PR, the repo's CI check and up-to-date branches.

**Done when:** `GATE PASSED`; no file you added holds a secret; `AGENTS.md` describes this repo; your CI [skips drafts](docs/github-actions.md#ci-and-drafts);
and you merged nothing, unless the owner said to. Then tell the person which sign-in is left ([README](README.md#install)) and how to
run a ticket: `ticket-to-pr T-001`.

## Update and uninstall

```bash
ticket-to-pr update --check      # what is out of date
ticket-to-pr update              # update the kit, then this repo's kit files
ticket-to-pr uninstall --check   # what would go
ticket-to-pr uninstall           # take the kit out of this repo
```

Nothing is committed: with a committed kit, review the diff and open a PR.

**Update** replaces only the kit's own files (standards, skills, ticket template, the `AGENTS.md` block), and `scripts/check.sh` while
nobody edited it. What it prints:

| Word | Meaning |
|---|---|
| `stale`, `missing` | `update` fixes it |
| `edited` | your own `check.sh`: never replaced. It prints a `diff` command; port what you want. |
| `differs` | a file repos tune (`.golangci.yml`, `.claude/settings.json`): compare by hand if you want the kit's changes |
| `old` | a workflow you edited that lacks something the kit's now has: copy it by hand |

- It knows an unedited older file from the kit's git history. A kit that is a shallow clone may call one edited:
  `git -C ~/.ticket-to-pr fetch --unshallow`.
- **Skills** moved from `.claude/skills` to `.agents/skills`; both work. `update` moves the kit's own two and prints the commands that move yours.
- It warns when `CLAUDE.md` lacks the line `@AGENTS.md`: Claude Code run by hand would not read `AGENTS.md`.
- Without the command: `git -C ~/.ticket-to-pr pull`, then `~/.ticket-to-pr/install.sh --update [--check] <repo>`.

**From a local kit to one in the repo:** run `ticket-to-pr uninstall`. If you had edited the gate, it stays in `.ticket-to-pr/kit/scripts/`: move it to
`scripts/check.sh`, delete `.ticket-to-pr/kit`, and take the line `/.ticket-to-pr/` out of `.git/info/exclude`, or git
keeps ignoring the settings. Then install again with `--local --commit`.

**Uninstall** removes the kit's unedited files, its `AGENTS.md` block, `.gitignore` lines and pre-push hook. It keeps and lists edited files,
tickets, plans and settings.

**Remove it from the machine**, when no repo uses it (the brew tools stay):

```bash
ticket-to-pr clean --older-than 0d
docker images -q ticket-to-pr-agent | xargs -r docker rmi -f
docker volume ls -q --filter name=tp-cache --filter name=tp-gate-cache --filter name=tp-live-cache | xargs -r docker volume rm
colima delete ticket-to-pr
rm -r ~/.cache/ticket-to-pr ~/.ticket-to-pr ~/.local/bin/ticket-to-pr
rm -f ~/.claude/skills/ticket-to-pr ~/.codex/skills/ticket-to-pr ~/.copilot/skills/ticket-to-pr
for k in CLAUDE_CODE_OAUTH_TOKEN COPILOT_GITHUB_TOKEN COPILOT_APP_CLIENT_ID COPILOT_APP_REFRESH_TOKEN COPILOT_APP_TOKEN; do
  security delete-generic-password -s ticket-to-pr -a "$k"    # "could not be found" is fine
done
rm -rf ~/.config/ticket-to-pr ~/.config/ticket-to-pr.env    # your settings and, on Linux, your tokens
```

Then take the lines for them out of your shell's startup file.
