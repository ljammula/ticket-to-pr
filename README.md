# ticket-to-pr

Write a ticket in markdown. An agent plans it, builds it and opens a pull request. You review and merge.

```text
 you, or your agent's terminal         your Mac: the runner
+----------------------------+      +------------------------------------+
| ticket-to-pr T-001         | ---> | fresh clone, then plan (waits)     |
| PLAN READY: read it, then  | <--- |   v                                |
| ticket-to-pr --approve     | ---> | container: the agent               |
|                            |      |   no keys, only its own sign-in    |
| (Claude, Codex or Copilot  |      |   v                                |
|  can run this for you)     |      | guard --> gate (no keys, 1 retry)  |
| DONE: PR link              | <--- | push + PR --------------> GitHub PR --> you review
+----------------------------+      +------------------------------------+
```

![A real run on a sample Go repo: the plan waits, then --approve builds it](docs/demo/demo.gif)

- **Agents:** Claude Code, Codex or GitHub Copilot, on your own subscription.
- **Stacks:** Go, Python, Node.
- **Where:** your Mac (the agent cannot reach your keys), or GitHub Actions.
- **Safety:** a PR opens only after the repo's gate passes. Nothing merges without you.

## Install

From the repo you want to use it in:

```bash
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

Leave out `--local` for GitHub Actions. On a Mac it also installs docker-compose, jq and gh if missing, and
`~/.docker/config.json` if you have none, so docker finds Homebrew's compose (with one, it prints the line to add).
When no docker answers it installs colima and docker and creates the runner's VM (`colima start ticket-to-pr`),
except that an installed but stopped Docker Desktop stops it: start Desktop and run it again
(`TICKET_TO_PR_COLIMA=1` makes the VM anyway). A docker that answers (Docker Desktop, OrbStack) is used as it is,
untested: check the network lock there with `bash ~/.ticket-to-pr/tests/egress-live.sh`. Once the runner's VM
exists, runs use it whenever `DOCKER_HOST` is unset, even if another docker answers. With `--local` the kit
stays in `.ticket-to-pr/kit/` (ignored through `.git/info/exclude`; nothing is committed, no install PR; a git
worktree of the repo uses the main checkout's); `--commit` puts it in the repo to share, as Actions does. A run that opens PRs stops at the start
unless `gh` is signed in (`gh auth login`).

**On Linux** `get.sh --local` installs nothing for you: have Docker 26 or later with the compose plugin
(reachable without sudo: your user in the `docker` group), jq, git, gh and curl on `PATH`. There is no
keychain the runner reads, so keep agent tokens in your environment (below). Behind a corporate proxy set
`TP_UPSTREAM_PROXY=host:port`, and put its root certificate (`.crt`) in `$TP_HOME/ca` (default
`~/.cache/ticket-to-pr/ca`) so the boxes trust it.

Then make `scripts/check.sh` the repo's real check, prove it with `ticket-to-pr --gate-only` (until `GATE
PASSED`; it gates what a commit of your working tree would hold, never ignored files such as `.env`) and run
`ticket-to-pr doctor`. `ticket-to-pr clean` removes old run folders and anything ended runs left in Docker. [INSTALL.md](INSTALL.md) has the steps. To hand the install to your
coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

## Sign in an agent (once per Mac)

| Agent | Sign in |
|---|---|
| Claude | `claude setup-token`, then `security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w` |
| Codex | `codex login` |
| Copilot | macOS only, where personal access tokens are not allowed: a GitHub App with no permissions, then `ticket-to-pr login --agent copilot <its client id>` (it keeps its tokens in the keychain; steps: [Copilot through a GitHub App](local/README.md#copilot-through-a-github-app)). Otherwise, and on Linux: a fine-grained token with only **Copilot Requests**, saved as `COPILOT_GITHUB_TOKEN` the same way (steps: top of [`local/agents/copilot.sh`](local/agents/copilot.sh)). |

On Linux, instead of `security`: put `export CLAUDE_CODE_OAUTH_TOKEN=<token>` (or `COPILOT_GITHUB_TOKEN`) in
`~/.config/ticket-to-pr.env` with an editor, `chmod 600` it, and source it from `~/.bashrc`. `ticket-to-pr
doctor` prints the same steps.

## Run a ticket

1. `mkdir -p backlog`, copy `.ticket-to-pr/kit/backlog/TEMPLATE.md` (committed kit: `backlog/TEMPLATE.md`) to
   `backlog/T-001-short-name.md`, fill it in, set `status: ready`.
2. From the repo: `ticket-to-pr T-001`. On Actions: **Actions > Ticket to PR > Run workflow**, or
   `gh workflow run ticket.yml -f ticket=backlog/T-001-short-name.md -f agent=claude`.
3. Review the PR. It opens as a draft: mark it ready for review once you have read it (`gh pr ready <n>`, as the
   `DONE` line says). GitHub runs `pull_request` (and `pull_request_target`) jobs on a draft too: a draft holds back
   only jobs that check for one (`if: github.event.pull_request.draft == false`), as the kit's workflows do. Give
   each of the repo's own CI jobs that hold secrets or run the change's code that condition, and `ready_for_review`
   among its `pull_request` types (without it, marking the PR ready runs nothing, and a required check skipped by
   `if:` reads as passed); `ticket-to-pr doctor` and `--gate-only` name jobs that lack either, reading loosely.
   Give its `on: push` jobs a branch filter (`branches: [main]`): the run pushes a `ticket/<slug>-<agent>-<stamp>`
   branch. See [CI and drafts](local/README.md#ci-and-drafts). `TP_PR_READY=1` opens it ready instead, for a repo
   whose CI holds no secrets and runs nothing on the open network.

Options: `--agent claude|codex|copilot|opencode|external` (default `claude`, or `TP_AGENT`; `opencode` runs on a
model you serve yourself, `external` waits for any agent outside the box), `--model <name>` (default: the
agent's own; on Actions the **model** field), `--no-pr`. All options, settings and run output:
[local/README.md](local/README.md#run-tickets).

### Review a plan

Every ticket is planned first (`plan: skip`: no plan; `plan: auto`: no wait unless a risky path). Planning runs on
the Mac only.

```text
 ticket-to-pr <id>
        |
        v
 PLAN READY  <--------------------------------+
   plan in .ticket-to-pr/plans/<id>/          |  PLAN REVISED
        |                                     |  (agent rewrote it)
        +-- optional: write feedback.md,      |
        |   run ticket-to-pr <id> ------------+
        |
        |  1. edit the plan files
        |  2. ticket-to-pr --approve <id>
        v
 BUILDING  agent, guard, gate
        |
        v
 DONE  draft PR: review, mark ready, merge
```

| State (the run's last line) | Do |
|---|---|
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | Edit the plan files, then `ticket-to-pr --approve <id>`. |
| `PLANNED` (plan in a draft PR, via `--plan-pr`) | Add the `plan-approved` label, then `ticket-to-pr <id>`. |
| `DONE` | Review the draft PR, mark it ready, merge. |
| `NOT DONE` | Read the reason and the run folder it names. Fix the ticket, rerun. |

Each waiting plan's folder has a `REVIEW.md` with these steps for that ticket. The folder is gitignored: a PR
carries code, never a plan. Details: [Plan before code](local/README.md#plan-before-code).

**From your agent's terminal.** `get.sh --local` links the `ticket-to-pr` skill into `~/.claude/skills`,
`~/.codex/skills` and `~/.copilot/skills`, for the agents you have. Say "run T-003 with ticket-to-pr": the agent
starts the run and reports the PR or the failure. A waiting plan comes to you in the chat: the approach, each
design question with its pick, the phases. Answer there ("go", "Q1 B, then build", "revise: ..."); the agent turns
that into `--approve` or `feedback.md`. It never does the ticket's work, approves a plan only when you say so,
and otherwise works as usual. Codex's default sandbox blocks the runner; `ticket-to-pr doctor` says so: run
ticket-to-pr outside it. See [`skills/ticket-to-pr/SKILL.md`](skills/ticket-to-pr/SKILL.md).

**Locked network and red on base.** The agent's container reaches only package registries, the repo's
`.ticket-to-pr/allow-hosts` (public hosts; a host on your machine or network only from your own
`$TP_HOME/allow-hosts`) and its own model API, through a logging proxy; the gate's, only the first two. After
the gate, the change's tests must fail on the base commit, or the PR carries a warning. Prove the lock on your
machine with `bash tests/egress-live.sh`: its last line must start `0 failed` (checks that cannot apply there,
such as Colima's host name under Docker Desktop, are listed as not applicable). See
[What the agent can reach](local/README.md#what-the-agent-can-reach).

**Services.** `.ticket-to-pr/compose.yml` (from the default branch) may start what the tests need, such as a
database, locked in like the boxes. Each service runs a published `image`: `build` is refused (this machine's
Docker would run it outside the lock), as is anything that reaches past a container: host namespaces,
`privileged`, `cap_add`, `devices`, `device_cgroup_rules`, `cgroup_parent`, `security_opt`, `sysctls`,
`extra_hosts`, `dns`, a `logging` driver, `container_name`, a `network_mode` other than `none`, a named or
external volume or network (any volume on this machine). A bind mount, `env_file` or secret file must be inside
the repo, not the repo itself, and hold no `.git`. The refusal names each key; `live.sh` checks the same way.

**Is it worth it on your repos?** `eval/` mines tasks from a repo's own history and scores the runner against a
bare agent on hidden tests: [eval/README.md](eval/README.md).

## Limits

- The agent's PR can be wrong. The gate and the review catch a lot, not everything: you are the last check.
- Planning runs on the Mac only.
- A Go test that fails and then passes on a rerun (`GO_TEST_RERUNS`, default 2; 0 turns reruns off) passes the
  gate with a `FLAKY` warning only if it is in no test file the change added or edited and also fails on the base
  in one of 3 runs; a build failure, a detected race or a `go test` timeout is never rerun, nor is the repo's own
  `make test`. A flaky test that does not fail on the base in those 3 runs fails the gate: rerun it. A test a
  person listed in `.ticket-to-pr/flaky-tests` on the default branch (INSTALL.md step 3) is skipped in one rerun
  of its package, with a `QUARANTINED` warning, when only listed tests failed and the change touched none; the
  repo's `make` targets never run it. A listed test that would have caught a real regression is skipped all the
  same: the change ships with only that warning.
- Not yet run on a Mac: this version (the locked network, compose services, red on base, the doctor's checks,
  `tests/egress-live.sh`) has run only on Linux with native Docker 29 and under bash 5 and 3.2. Under Colima or
  Docker Desktop the network may behave differently: run `bash tests/egress-live.sh` there first. The Node
  gate was tested on a Mac only, with earlier versions, before the network lock.
- Copilot Free has no model picker: leave `--model` empty. Paid Copilot plans are untested.
- If your org allows only its own actions, fork this repo into the org and point the workflows at the fork.

More: [INSTALL.md](INSTALL.md) (setup, reviewer, `ticket-to-pr doctor`, update, uninstall),
[local/README.md](local/README.md) (the Mac runner), [AGENTS.md](AGENTS.md) (changing the kit itself).
