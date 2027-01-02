# ticket-to-pr on GitHub Actions

For a repo that runs tickets on Actions, and for anyone whose repo has CI. Install the kit first, without `--local`:
[INSTALL.md](../INSTALL.md). On Actions there is no plan step, and each ticket is one agent job.

Run a ticket: **Actions > Ticket to PR > Run workflow**, or

```bash
gh workflow run ticket.yml -f ticket=backlog/T-001-short-name.md -f agent=claude
```

## Secrets

Turn on Actions and install the [Claude GitHub App](https://github.com/apps/claude). A person sets the secrets, in their own
terminal, with `gh secret set NAME -R <owner>/<repo>`:

| Secret | When | Value |
|---|---|---|
| `CLAUDE_CODE_OAUTH_TOKEN` | always | from `claude setup-token` |
| `TICKET_APP_PRIVATE_KEY` | always | the publishing app's key (below) |
| `CODEX_AUTH_JSON` or `OPENAI_API_KEY` | Codex | `gh secret set CODEX_AUTH_JSON -R <owner>/<repo> < ~/.codex/auth.json`; again after `codex login` refreshes it |
| `COPILOT_GITHUB_TOKEN` | Copilot | fine-grained, only **Copilot Requests**, repository access "Public repositories" (steps: top of `local/agents/copilot.sh`). The Copilot GitHub App is for the local runner only. |
| `TICKET_BOT_TOKEN` | only without the app | the old way: a long-lived token that can push and open PRs here. Delete it once the app works. |

The agent job can read its agent's own sign-in, Claude's and Codex's too: the login relay is for the local runner only.

Does your organization allow only its own actions? Fork this repo into it and point the workflows at the fork.

Then require the checks `gate` and `secret-scan` in branch protection.

## The publishing app

The `publish` job opens the PR with a token it makes for each run from a GitHub App of yours. The token reaches this repo alone, lasts at
most an hour and is revoked when the job ends. A person sets the app up once:

1. Create it: github.com/settings/apps/new (an org: github.com/organizations/<org>/settings/apps/new). Any unique name; homepage: the repo's
   URL; under Webhook, untick **Active**; "Where can this GitHub App be installed?": **Only on this account**.
2. Repository permissions, nothing else: **Contents**, **Pull requests** and **Commit statuses**, each read and write. **Metadata**
   read-only comes with them.
3. Copy its **Client ID** (starts with `Iv`), then **Generate a private key** (a `.pem` downloads).
4. **Install App** on your account, **Only select repositories**: the repos that run tickets.
5. In your own terminal, for each repo:

   ```bash
   gh variable set TICKET_APP_CLIENT_ID -R <owner>/<repo> -b <client id>
   gh secret set TICKET_APP_PRIVATE_KEY -R <owner>/<repo> < key.pem
   ```

   Then delete the `.pem`; the app can make a new key at any time.
6. Run a ticket. Its PR comes from `<app name>[bot]`. If you used `TICKET_BOT_TOKEN` before, delete the secret and revoke the token.

With only one of the variable and the key set, publishing stops and names the missing part. With neither, it uses `TICKET_BOT_TOKEN`
with a warning, and stops when that is missing too.

## CI and drafts

This matters for the local runner too. PRs open as drafts so that you read the change before your CI runs it with secrets. But GitHub runs
CI on a draft like on any PR, unless the job checks. Two things to fix in your repo's workflows:

**1. Jobs on `pull_request`** that hold secrets or run the change's code must skip drafts:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]   # without the last, marking it ready runs nothing
jobs:
  test:
    if: github.event.pull_request.draft == false
```

**2. Workflows on `push`** run as soon as the runner pushes a `ticket/...` branch, before any PR. Limit them:

```yaml
on:
  push:
    branches: [main]        # or: branches-ignore: ['ticket/**']
```

Also check:

- `on: create`: it runs when the branch is made, and takes no branch filter.
- `workflow_run` jobs that check out the run's head (`github.event.workflow_run.head_sha`): no draft check holds them. Put
  `branches-ignore: ['ticket/**']` under `workflow_run:`.
- `pull_request_target` jobs that check out the PR's head: they run the change with secrets and a token that can write, so they need the draft check.
- `issue_comment` jobs that check out a PR's head: start them only on a comment that begins with the command (`startsWith`).
- A required check that its `if:` skipped counts as passed.

`ticket-to-pr doctor` and `--gate-only` read the workflows on the default branch and name each job to look at, and each file they cannot
read for sure. The reading is loose: any `if:` that mentions `draft` counts as the check, so read every job that holds secrets yourself. A
job with no secrets that you are happy to run on any change (a linter, a secret scan) can stay as it is.

`TP_PR_READY=1` (on Actions, the repo variable of that name) opens PRs ready instead of as drafts. Only for a repo whose CI holds no secrets
and runs nothing on the open network.

**The kit's own workflows** already do this: `ci.yml` and `claude-review.yml` skip drafts, and a push starts `ci.yml` on `main` only. `claude.yml` (an
`@claude` comment asks Claude to push a fix) does not run on a draft, a PR from a fork, a comment the runner posted, or a PR that changes
`.agents/` (or what a link in it leads to), `rules.md` or `REVIEW.md`: a person makes that fix. It gives Claude the comments of the person who
asked and of the review bots; to add others, pass their logins and the bots' as `comments-from` (see `fix.yml`).
The runner breaks each `@`, `#N` and `://` in the agent's words with a zero-width space, so they trigger nothing.

## Updates

Workflows follow the `@v2` tag. A repo on `@v1` changes `@v1` to `@v2` in `.github/workflows/ticket.yml` and copies the `agent` and `model`
inputs from [the template](../template/.github/workflows/ticket.yml). The rest of the kit's files: [INSTALL.md](../INSTALL.md#update-and-uninstall).
