# The Mac runner

`run.sh` works your tickets on your Mac, one at a time, and opens a PR for each that passes the repo's gate
(flow: [README](../README.md)). Use it when Actions or repo secrets are not an option.

## Set up

`get.sh --local` does this ([README](../README.md#install)). By hand, then [sign in an
agent](../README.md#sign-in-an-agent-once-per-mac):

```bash
brew install colima docker docker-compose jq gh
colima start ticket-to-pr --cpu 4 --memory 4 --disk 60   # run.sh restarts this VM after a reboot
```

**Behind a TLS-inspecting proxy** (Zscaler, Netskope) the image build fails with `curl: (60) SSL certificate
problem`. Put the proxy's root certificate (PEM, ending `.crt`) in `~/.cache/ticket-to-pr/ca/`; the next run
rebuilds the image to trust it, with TLS checks on. For Zscaler the first run finds its root in the keychain and
does this itself. To export another:

```bash
mkdir -p ~/.cache/ticket-to-pr/ca && security find-certificate -a -c "<the root's name>" -p > ~/.cache/ticket-to-pr/ca/proxy-root.crt
```

Optional repo files (`.ticket-to-pr/compose.yml`, `env`, `memory`, `plan-paths`, `secrets`, and
`scripts/check-live.sh`) are described in
[INSTALL.md](../INSTALL.md#2-make-scriptschecksh-the-repos-real-gate). The agent cannot change them.

## Copilot through a GitHub App

Use this when your org does not allow personal access tokens. A GitHub App with no permissions gives
Copilot a token (`ghu_...`) that can use Copilot and nothing else: it cannot read private code, push or
create anything. It is not a personal access token, and Copilot still signs in normally, so your org's
Copilot policies apply. Takes about five minutes, once per Mac.

**1. Register the app** (do not install it anywhere afterwards).

| Whose app | Open | Who can |
|---|---|---|
| Your org's (recommended for work) | `https://github.com/organizations/<org>/settings/apps/new` | an org owner, or an App manager they name |
| Your own | <https://github.com/settings/apps/new> | you |

Fill in only these; leave everything else as it is:

| Field | Value |
|---|---|
| GitHub App name | anything unique, e.g. `<org>-ticket-to-pr-copilot` |
| Homepage URL | `https://github.com` |
| Callback URL | empty |
| Expire user authorization tokens | on (the default) |
| Enable Device Flow | **on** |
| Webhook → Active | **off** |
| Repository, Organization and Account permissions | all **No access** (the default) |
| Where can this GitHub App be installed? | Only on this account |

Click **Create GitHub App**. On the page that opens, copy the **Client ID** (it starts with `Iv`). The
Client ID is not a secret; you need no client secret and no private key.

**2. Sign in**, in your own terminal (never from an agent):

```bash
ticket-to-pr login --agent copilot <client id>
```

It prints a code: open <https://github.com/login/device>, enter it and approve. It ends with
`signed in`. The client id, an 8-hour token and a refresh token go into the keychain (service
`ticket-to-pr`).

**3. Check it**, from a repo with the kit:

```bash
ticket-to-pr doctor --agent copilot   # ✅ agent copilot is signed in
ticket-to-pr --agent copilot T-001
```

A stored fine-grained token (`COPILOT_GITHUB_TOKEN` in the keychain) wins over the app. To use the app,
remove it: `security delete-generic-password -s ticket-to-pr -a COPILOT_GITHUB_TOKEN`.

**After that**

- Nothing to renew: each ticket renews the token from the refresh token when needed. Sign in again
  only after 6 months unused, or when a run says `ticket-to-pr login --agent copilot ...`.
- Run one batch at a time: a renewal retires the old token, so a second batch running in parallel can
  cut off the first one's ticket.
- To revoke: delete the app (its settings → Advanced → Delete GitHub App), which ends every token it
  issued, or remove your authorization at <https://github.com/settings/apps/authorizations>.
- For your security team: a GitHub App user token from an app with no permissions, no installation
  and an 8-hour expiry; the runner refuses it if it can see any private repo.
- Local runner only. On Actions use a fine-grained token ([INSTALL.md](../INSTALL.md)).

| You see | Do |
|---|---|
| `GitHub refused client id ... (device_flow_disabled)` | Turn on **Enable Device Flow** in the app's settings |
| `GitHub sent no refresh token` | Turn on **Expire user authorization tokens**, then sign in again |
| `can see private repos` | The app has permissions or an installation: set all permissions to No access and uninstall it |
| `GitHub did not refresh the Copilot sign-in (bad_refresh_token)` | Sign in again (step 2) |

## Run tickets

```bash
ticket-to-pr T-001 [T-002 ...]           # backlog/T-001-*.md, in turn; Claude, default model
ticket-to-pr --agent codex --model gpt-5.6-luna T-002
ticket-to-pr --gate-only                 # just the gate
ticket-to-pr prune --days 30 [--check]   # remove run folders older than 30 days
ticket-to-pr login --agent copilot <client id>   # Copilot through a GitHub App, not a token (below)
```

A ticket is its id or its file: markdown with `status: ready`. `ticket-to-pr doctor` checks the Mac and the repo
and changes nothing, except renewing a Copilot app sign-in that has expired. The command `ticket-to-pr` is put in `~/.local/bin` by `get.sh --local`. From any folder: `~/.ticket-to-pr/local/run.sh [options] /path/to/repo T-001`.

| Option | What it does |
|---|---|
| `--agent claude\|codex\|copilot` | Default `TP_AGENT`, else `claude`. Add one: [agents/README.md](agents/README.md). |
| `--model <name>` | Default `TP_MODEL`, else the agent's own. A name the agent does not offer fails the ticket. |
| `--no-pr` | Stop after the commit; no push. |
| `--approve` | Build a plan you reviewed. |
| `--plan-pr` | Put the plan in a draft PR for a coworker. |
| `--rebuild` | Rebuild the container image, after a kit update. |
| `--days N` | With `prune`: remove run folders (clone and logs) older than N days. Required, no default. |
| `--check` | With `prune`, `update` or `uninstall`: list what would change, change nothing. |
| `--gate-only` | Run the gate on the working tree as it is, with the repo's services. Separate from the base gate below. |

A run works on the default branch as origin has it, not your checkout; its logs and clone stay in
`~/.cache/ticket-to-pr/runs/`. Each ticket ends with one line:

```text
PLAN READY T-001: it needs your review (every plan waits for your review unless the ticket says plan: auto)
DONE T-001 in 12 min: https://github.com/<owner>/<repo>/pull/42
NOT DONE T-001 after 19 min: gate failed. Work kept in ~/.cache/ticket-to-pr/runs/<run>
```

**Base gate.** Before the first ticket, the runner runs the gate in the box on the commit tickets start
from (origin's default branch), with the repo's services. If it fails, no agent starts: one line says the
gate fails on the base, not because of a ticket, names the log, and the run exits 1. That points at the base
or the box (an image change, a dependency). A pass is remembered in `~/.cache/ticket-to-pr/base-gate/` for
that commit, image and gate file, so the next run on the same ones skips it; a failure is not remembered.

**Local or committed kit.** A local kit (default with `--local`) is the repo's ignored `.ticket-to-pr/kit/`.
Each run copies it into its clone and commits none of it: the kit's `AGENTS.md` goes after the repo's own, and
`compose.yml`, `env` and `plan-paths` come from your checkout unless the default branch tracks them. Tracked files are put back before the guard reads the
change, and the gate is copied in fresh before it runs, so the agent cannot weaken it. A committed kit
(`--commit`, or Actions) is read from the default branch; if it is not merged there, the run stops before any
agent starts and names the missing files. There, a ticket merged in `backlog/` is set to `in-review` by its PR.

**PR bodies.** If the default branch has a PR template (`.github/`, the root or `docs/`), the body uses it with
its HTML comments dropped and no checkbox ticked: the agent's summary (at most 8 lines) under the heading about
a summary or description, the ticket and `Closes #N` under the issue or context, the gate's result and the
ticket's outcome under testing or verification, the rest in a `## ticket-to-pr` section. With no template the
body is the runner's own layout.

### Tests that need keys

After you have reviewed a PR's diff (settings come from the default branch: committed kit only):

```bash
~/.ticket-to-pr/local/live.sh /path/to/repo 42     # PR #42
security add-generic-password -s ticket-to-pr -a <NAME> -w   # save each key once
```

It runs `scripts/check-live.sh` on the PR's code with the keys named in `.ticket-to-pr/secrets`, and posts the
result to the PR. Use test keys with a spending cap: the PR's code runs with them. Its own cache volume
(`tp-live-cache-<repo>-<hash>`) keeps the agent from leaving code that later runs with keys.

## Plan before code

Every ticket gets a plan first, unless it says `plan: skip`. The agent writes only the plan: research, a design
discussion with open questions, an outline of testable phases.

```text
ticket --> plan --> waits in backlog/plans/<id>/   (your checkout, gitignored; edit it freely)
                    |
   +----------------+--------------------+-----------------------------------+
   | --approve      | feedback.md        | --plan-pr: draft PR for a coworker
   |                | + rerun            |   comments + rerun --> plan revised
   |                |   --> plan revised |   label plan-approved + rerun --+
   v                                                                       |
 build <-------------------------------------------------------------------+
   v
 guard --> gate --> PR (code only); backlog/plans/<id>/built.md names it
```

`--approve` builds your edited plan and any `feedback.md`; the PR says the plan was reviewed. After a build the
folder holds the plan, your feedback and `built.md`; running the ticket again plans it afresh.

| `plan:` in the ticket | What happens |
|---|---|
| none, or `review` (the template's value) | The plan waits for you. |
| `auto` | Built straight away, unless the plan touches a path in `.ticket-to-pr/plan-paths`. |
| `skip` | No plan; built straight away. |

`plan-paths`: one glob per line (`migrations/*`, `*.proto`); `*` also matches `/`.

Whatever the mode, a plan whose file list names a protected path (see `local/lib/guard.sh`) is not built, and `--approve` does not build it either: the run ends `NOT DONE`, exit 1, with the plan saved in `backlog/plans/<id>/`. A person makes that change.

On a plan PR, rerun the ticket (without `--plan-pr`):

| On the draft PR | The next run |
|---|---|
| New comments | Revises the plan, pushes it, comments. |
| Label `plan-approved` | Builds on the same branch, takes the plan files off it (the merge brings only code), counts the comments as decisions, marks the PR ready. |
| Nothing new | Says the plan is waiting, stops. |
| Code already there | Says so, stops. Merge or close the PR first. |

Only comments from people with write access reach the agent. Private repos on GitHub Free have no draft PRs: the
plan PR is then a normal PR. A PR that changes a risky path without a reviewed plan opens with a warning to read
the code. Copilot's free plan has about 50 premium requests a month and planning doubles them per ticket: use
`plan: skip` on small tickets.

## What the agent can reach

The agent and the gate each run in a container as your user, with no extra privileges. The gate's container has
no sign-in either.

```text
  inside the container                 cannot reach
+-------------------------------+
| the ticket's clone            |      your keys, /Users, host environment
| a throwaway .git              |      the clone's real .git
| the agent's own sign-in       |      the docker socket
| services from compose.yml     |      Go and Git credentials
+---------------+---------------+
                | network: the agent's API and package registries,
                v          and anything listening on your Mac
```

Keys reach a container only through `live.sh`, after you read the diff.

### Private Go modules

The container has no Git credentials. When `go env GOPRIVATE` is set on your Mac and the repo has a `go.mod` at
its root:

```text
Mac: go mod download with your sign-in     container: loads them into the     agent and gate run
(what the default branch's go.mod needs) -> the repo's module cache        -> with GOPRIVATE set
```

A private module the agent adds fails to download, and its name never goes to a public proxy: add it on the
default branch first. Each repo has its own cache volume (`tp-cache-<repo>-<hash>`), so an agent sees no
other repo's private modules.

## Settings

Environment variables, all optional:

| Variable | Default | Sets |
|---|---|---|
| `TP_HOME` | `~/.cache/ticket-to-pr` | where runs and logs go |
| `TP_IMAGE` | `ticket-to-pr-agent:7` | the image; for another system tool build `FROM` it and point this at yours |
| `TP_AGENT_TIMEOUT` | `3600` | seconds per agent attempt |
| `TP_GATE_TIMEOUT` | `1800` | seconds for the gate |
| `TP_BOX_MEMORY` | `3g` | memory for one run, a size in GB such as `6g`; overrides `.ticket-to-pr/memory` |
| `TP_CA_DIR` | `$TP_HOME/ca` | extra root certificates (`*.crt`); an empty folder turns off the Zscaler lookup |

Each container gets 3 GB in a 4 GB VM. When a repo asks for more, the runner restarts the VM with that plus 1 GB
for services (about a minute). It never shrinks it; to shrink, run `colima stop ticket-to-pr`, then
`colima start ticket-to-pr --memory 4`. A gate killed for memory exits 137.
