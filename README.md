# ticket-to-pr

Write a ticket in markdown. An agent turns it into a pull request. You review and merge.

```
ticket.md ─► plan ─► agent writes tests and code ─► gate (lint, tests, audit) ─► PR ─► you review
```

- **Agents:** Claude Code, Codex or GitHub Copilot, on your own subscription.
- **Stacks:** Go, Python and Node.
- **Where it runs:** on your Mac (the agent works in a container with no access to your keys), or
  on GitHub Actions (Go and Python).
- **Safety:** a PR opens only after the repo's gate passes, and nothing merges without you.

## Install

From the repo you want to use it in:

```bash
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

Leave out `--local` to run tickets on GitHub Actions instead of your Mac.

This puts the kit in `~/.ticket-to-pr`. On a Mac with `--local`, it also installs what the runner
needs (colima, docker, jq, gh) and creates its VM, skipping anything you already have.

With `--local`, the kit's files for this repo go in `.ticket-to-pr/kit/`, which git ignores (through
`.git/info/exclude`, which is never committed). Nothing is added to the repo and there is no
install PR. Each ticket's clone gets a copy of the kit, and the PR carries only the change. Your
tickets go in `backlog/`, which is ignored too.

Then finish the setup:

1. **Make `.ticket-to-pr/kit/scripts/check.sh` the repo's real check.** If the repo already has
   one (`make verify`, a CI job), call it from there. The install picks the repo's make targets
   when it has them.
2. **Prove it works:** `ticket-to-pr --gate-only` and repeat until it prints `GATE PASSED`.
3. **Check it:** `ticket-to-pr doctor`.

To share the kit with your team, so everyone runs the same reviewed gate and the PR reviewer
reads the kit's review rules, add `--commit`: the kit's files then go in the repo, and you merge
them through a PR. GitHub Actions always works this way.

On GitHub Actions, you also set a few secrets and turn on branch protection. The install prints
the list.

[INSTALL.md](INSTALL.md) has the details: services such as Postgres, tests that need keys, big
repos, and the GitHub Actions setup. You can also hand the install to your coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

## Sign in an agent (once per Mac)

Pick one:

| Agent | Sign in |
|---|---|
| Claude | `claude setup-token`, then save the token: `security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w` |
| Codex | `codex login` |
| Copilot | Make a fine-grained token with only the **Copilot Requests** permission and save it as `COPILOT_GITHUB_TOKEN` the same way. Steps are at the top of [`local/agents/copilot.sh`](local/agents/copilot.sh). |

## Run a ticket

1. Copy `.ticket-to-pr/kit/backlog/TEMPLATE.md` to `backlog/T-001-short-name.md`, fill it in
   and set `status: ready`. (With a committed kit: copy `backlog/TEMPLATE.md` and merge the ticket.)
2. Run it:

   ```bash
   cd /path/to/repo
   ticket-to-pr T-001
   ```

   On GitHub Actions: **Actions → Ticket to PR → Run workflow**, or
   `gh workflow run ticket.yml -f ticket=backlog/T-001-short-name.md -f agent=claude`.
3. Review the PR it opens.

Options:

- `--agent claude|codex|copilot`. The default is `claude`, or `TP_AGENT` if you set it.
- `--model <name>` picks the model, such as `sonnet` or `gpt-5.6-luna`. Leave it out for the
  agent's default. On Actions, use the **model** field.
- `--no-pr` stops after the commit, without pushing.

`ticket-to-pr` comes with `get.sh --local`; the long form is
`~/.ticket-to-pr/local/run.sh [options] /path/to/repo T-001`. More in [local/README.md](local/README.md#run-tickets).

Every ticket is planned before any code is written, and every plan waits for you: the run stops
and you approve the plan (`--approve`) or ask for changes. Add `plan: auto` to a ticket to build
its plan straight away, or `plan: skip` for a trivial change with no plan. A plan waiting for review is saved in
`backlog/plans/<ticket id>/`, next to the ticket: edit it, then build it with `--approve`. Every plan
stays there, gitignored: PRs carry code, not plans. Use `--plan-pr` instead when a coworker should
review it. See [Plan before code](local/README.md#plan-before-code).

### From your agent's terminal

`get.sh --local` also adds a `ticket-to-pr` skill for Claude Code, Codex and Copilot CLI (links
in `~/.claude/skills`, `~/.codex/skills` and `~/.copilot/skills`, for the agents you have). Ask
by name, for example "run T-003 with ticket-to-pr", and the agent starts the run, waits, and
reports the PR, the plan waiting for you, or why it failed. It doesn't do the ticket's work itself, and
it approves a plan only when you tell it to. Without the words "ticket-to-pr", your agent works as
usual. The skill is [`skills/ticket-to-pr/SKILL.md`](skills/ticket-to-pr/SKILL.md).

To track tickets on a GitHub Project board, open an issue for each ticket and put
`Closes #<issue>` in it. The merge moves the card to Done.

## Pick the reviewer

Every PR is reviewed against the **Code Review Rules** in the repo's `AGENTS.md`. The install
asks who applies them, or pass `--review`:

| `--review` | Who reviews | Turn it on |
|---|---|---|
| `claude` (default on Actions) | Claude, on every PR | Install the Claude GitHub App and set the secret `CLAUDE_CODE_OAUTH_TOKEN` |
| `copilot` | Copilot code review | Settings → Rules → Rulesets → "Automatically request Copilot code review" |
| `codex` | Codex code review | Connect the repo to Codex, then turn on Automatic review in Codex settings |
| `none` (default with `--local`) | You | Nothing |

You can pick more than one: `--review copilot,codex`. To change later, add or delete
`.github/workflows/claude-review.yml`, or flip the setting in Copilot or Codex.

## Keep a repo up to date

From inside the repo:

```bash
ticket-to-pr doctor           # is this Mac and this repo ready? changes nothing; says how to fix each problem
ticket-to-pr update --check   # what is out of date? (changes nothing)
ticket-to-pr update           # update the kit, then this repo's kit files
```

This updates only the files every repo shares: the standards, the agent skills and the ticket
template. It never touches the files a repo tunes for itself, such as `scripts/check.sh` and
`AGENTS.md`. Without the command: `git -C ~/.ticket-to-pr pull`, then
`~/.ticket-to-pr/install.sh --update /path/to/repo`.

On Actions, the workflows update on their own through the `@v2` tag. A repo still on `@v1` moves
by changing `@v1` to `@v2` in `.github/workflows/ticket.yml` and copying the `agent` and `model`
inputs from [the template](template/.github/workflows/ticket.yml).

To check a repo before you push: `./scripts/check.sh` runs the same gate as CI.
`SKIP_INTEGRATION=1` skips integration tests for a quick pass. Install with `--hook` to run it
before every push.

## Uninstall

From a repo:

```bash
ticket-to-pr uninstall --check   # what would go (changes nothing)
ticket-to-pr uninstall           # take the kit out of this repo
```

(Without the command: `~/.ticket-to-pr/install.sh --uninstall [--check] /path/to/repo`.)

It removes the files the kit added that are still the kit's copy, the ticket-to-pr block in
`AGENTS.md` (and `AGENTS.md` itself if only the kit's stub is left), `CLAUDE.md` if it is the kit's
one line, the kit's `.gitignore` lines and its pre-push hook. Files you edited, such as a tuned
`scripts/check.sh`, stay and are listed. Your tickets, plans and `.ticket-to-pr/` settings always
stay. Nothing is committed: review the diff and open a PR.

From a Mac (the local runner), when no repo uses it any more:

```bash
docker rmi ticket-to-pr-agent:4 ticket-to-pr-agent:3 ticket-to-pr-agent:2; docker volume rm tp-cache tp-live-cache   # the image and tool caches
colima delete ticket-to-pr                                                 # the runner's VM
rm -r ~/.cache/ticket-to-pr ~/.ticket-to-pr ~/.local/bin/ticket-to-pr      # run logs, certificates, the kit, the command
rm -f ~/.claude/skills/ticket-to-pr ~/.codex/skills/ticket-to-pr ~/.copilot/skills/ticket-to-pr   # the skill links
security delete-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN   # once per key you saved
```

The brew tools (colima, docker, gh, jq) stay: other things may use them.

## Limits

- The agent's PR can be wrong. The gate and the review catch a lot, not everything: you are the
  last check.
- Planning runs on the Mac only for now, not on Actions.
- Node is tested on the Mac only, not on Actions.
- Copilot Free has no model picker, so leave `--model` empty. Paid Copilot plans are not tested.
- If your company's GitHub org allows only its own actions, fork this repo into the org and point
  the workflows at the fork.

## More

- [INSTALL.md](INSTALL.md): the full install, for people and agents.
- [local/README.md](local/README.md): how the Mac runner works, what the agent can reach, settings, planning.
- [AGENTS.md](AGENTS.md): changing the kit itself.
