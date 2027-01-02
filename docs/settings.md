# Settings

Everything you can set for the local runner. GitHub Actions reads none of it: its workflow inputs do that job.

## Settings files

Put the ones you want in a file, one `KEY=value` a line, `#` for comments:

```text
# ~/.config/ticket-to-pr/config: every repo builds with Claude Sonnet, and Codex reviews
TP_AGENT=claude
TP_MODEL=sonnet
TP_REVIEW_AGENT=codex
TP_REVIEW_MODEL=gpt-6-luna
```

The install writes both files below with every setting commented out, and never replaces them. The first place that has a setting wins:

1. a flag: `--agent`, `--model`;
2. your shell: `TP_MODEL=opus ticket-to-pr T-001`, or an `export`. Set but empty counts;
3. the repo's `.ticket-to-pr/config`, in your checkout;
4. your own `~/.config/ticket-to-pr/config` (`$XDG_CONFIG_HOME` if set), for every repo;
5. the default.

Each run prints what it chose and from where, such as `model: sonnet (from global config)`.

- **By size.** Settings marked "by size" follow the ticket's `size:` line (`easy`, `medium` or `hard`; `medium` when it has none). `TP_PLAN_EASY=review` sets one size,
  `TP_PLAN=review` all of them; in one place, the size's own wins.
- **Values** are plain words (letters, digits, `. _ : / -`). Anything else stops the run and names the line.
- **Never a secret.** The repo's file may be committed, and the agent can read it. It cannot change it.
- **Shell only.** Settings that loosen the container, cost more or belong to one machine are refused in a file, so a repo cannot switch off the network lock for everyone.

## Every setting

**Where** says what takes it: **file** (a settings file or your shell) or **shell** (only your shell).

### Agent and plan

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_AGENT` | file | `claude` | the agent that plans and builds (`--agent`): `claude`, `codex`, `copilot`, `opencode`, `pi` or `external` ([agents](../local/agents/README.md)) |
| `TP_MODEL` | file | the agent's own | its model (`--model`), such as `sonnet` |
| `TP_PLAN` | file, by size | easy `skip`, medium and hard `review` | for a ticket with no `plan:` line: `review` (the plan waits for you), `auto` (built at once unless it touches `.ticket-to-pr/plan-paths`) or `skip` |
| `TP_EXPLORE` | file | `off` | `on`: for a ticket with no plan, a short session first finds the code and leaves the builder a note ([more](checks.md#the-explorer)) |
| `TP_BEST_OF` | shell | `1` | `2` to `5`: build each ticket that many times at once and keep the best ([more](checks.md#best-of-n)). About that many times the tokens |
| `TP_AGENT_TIMEOUT` | file | `3600` | seconds for one agent attempt; past it the ticket ends `NOT DONE` |

### Checks

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_GATE_RETRIES` | file, by size | `1` | more attempts after the guard or the gate says no (0 to 2) |
| `TP_GATE_TIMEOUT` | file | `1800` | seconds for the gate and for `live.sh`; also the longest one command of the `claude` agent may run |
| `TP_BASE_GATE` | shell | `on` | `off`: don't run the gate on the default branch first, as `--no-base-gate` |
| `TP_RED_ON_BASE` | file | `warn` | when the change's tests don't clearly fail without the change: `warn` on the PR, `block` the ticket, or `off` ([more](checks.md#red-on-base)) |
| `TP_TESTS_FIRST` | file, by size | `off` | `on`: a separate session writes tests from the ticket before the build ([more](checks.md#reproduce-first)). Its old name, `TP_REPRO`, still works; don't set both in one file. A kit from before January 1, 2027 refuses a shared file with the new name |
| `TP_EDIT_CHECK` | file | `off` | `on`: `scripts/check-repo.sh` runs after each of the agent's edits, and the agent hears of new problems at once ([more](checks.md#the-edit-check)) |
| `TP_MEMORY` | file | `off` | `on`: the runner records which checks failed in this repo, and shows the best five to the agent on later tickets. The agent writes none of it |
| `TP_MEMORY_DIR` | shell | `$TP_HOME/memory` | where those records live |

### Review by a second agent

[How it works](checks.md#cross-model-review).

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_REVIEW_AGENT` | file | none | the agent that reviews each change after the gate; none: no review |
| `TP_REVIEW_MODEL` | file | its own | its model |
| `TP_REVIEW` | file, by size | `on` | `off`: no review for that size |
| `TP_REVIEW_BLOCK` | file | `high` | what stops the ticket: `high` (a sure, serious finding), `strict` (also a review that did not finish) or `off` (nothing: findings go in the PR) |
| `TP_REVIEW_FIX` | file, by size | easy 0, medium 1, hard 2 | rounds the builder gets to fix blocking findings (0 to 3) |
| `TP_REVIEW_FENCE` | file | `warn` | a fix round that changes a file no finding names: `warn` on the PR, `file` stops the ticket, `lines` also stops it far from a finding's lines, or `off` |
| `TP_REVIEW_FENCE_SLACK` | file | `10` | how many lines away `lines` allows |
| `TP_REVIEW_TIMEOUT` | file | `900` | seconds for the review |

### The machine

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_BOX_MEMORY` | file | `3g` | memory for one box, such as `6g` ([more](#memory-and-cores)) |
| `TP_BOX_CPUS` | file | all the VM's | cores for one box, a whole number up to the VM's |
| `TP_BOX_WAIT` | file | `on` | a box waits until the VM has room for it beside the others; `off`: it starts at once |
| `TP_HOME` | shell | `~/.cache/ticket-to-pr` | where runs and logs go |
| `TP_IMAGE` | shell | `ticket-to-pr-agent:9` | the container image; build yours `FROM` it to add a system tool |
| `TP_CA_DIR` | shell | `$TP_HOME/ca` | extra root certificates (`*.crt`); an empty folder turns off the Zscaler lookup |
| `TP_UPSTREAM_PROXY` | shell | none | `host:port` of a corporate proxy to go through |

### What loosens the protection

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_PR_READY` | shell | off | `1`: open PRs ready, not as drafts. Only for a repo whose CI holds no secrets ([why](github-actions.md#ci-and-drafts)) |
| `TP_EGRESS` | shell | `on` | `off`: the container's network is open ([the lock](safety.md#the-network-lock)) |
| `TP_LOGIN_RELAY` | shell | `on` | `off`: Claude's and Codex's sign-ins go into the container ([the relay](safety.md#the-login-relay)) |
| `TP_AGENT_CACHE`, `TP_GATE_CACHE` | shell | `run` | `shared`: keep downloads between runs of one repo ([the risk](#shared-caches)) |

### For one agent

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_LOCAL_MODEL_URL`, `TP_LOCAL_MODEL_KEY` | shell | none | `opencode`, `pi`: your model server, and its key if it takes one |
| `TP_EXTERNAL_SECRETS` | shell | none | `external`: names of env vars (space-separated) whose values must not appear in the commit or the PR |
| `TP_EXTERNAL_WAIT` | shell | the agent timeout | `external`: seconds to wait for it |
| `TP_COPILOT_CONTINUES` | shell | `5` | `copilot`: its autopilot continuations per session |

## Memory and cores

Each box gets 3 GB in a 4 GB VM. When a repo asks for more, the runner restarts its VM with that plus 1 GB for services, or stops and says so when another run is
going. It never shrinks the VM: `colima stop ticket-to-pr`, then `colima start ticket-to-pr --memory 4`.

When something is killed for memory, the run says so. Build tools start a job per core, so raise `TP_BOX_MEMORY` or lower `TP_BOX_CPUS`; about 1 GB for each 2
cores works. Go and `nproc` see `TP_BOX_CPUS`, but Python's `os.cpu_count()` does not: pass the number yourself, as in `pytest -n 4`.
An old `.ticket-to-pr/memory` file still counts, with a note, when nothing else sets the memory.

## Shared caches

By default every gate run downloads the repo's dependencies again: on uber-go/zap about 490 MB and 85 seconds, against 5 seconds with a warm cache.
`TP_GATE_CACHE=shared` and `TP_AGENT_CACHE=shared` keep one volume per repo and save that time. The risk: each run then trusts what earlier runs left there, so
one hostile ticket can plant code that later tickets in that repo run. Use them only when you trust every ticket in the repo.
