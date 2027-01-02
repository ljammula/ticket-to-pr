# The local runner

Every command of `ticket-to-pr` on your own machine. New here? Start with the [README](../README.md).

- [Set up](#set-up), [on Linux](#on-linux)
- [Run tickets](#run-tickets), [how a run ends](#how-a-run-ends), [plan before code](#plan-before-code)
- [Revise a PR](#revise-a-pr), [revise every waiting PR](#revise-every-waiting-pr)
- [Status](#status), [history](#history-and-old-runs), [retry after an interruption](#retry-after-an-interruption)
- Elsewhere: [settings](../docs/settings.md), [rules and skills](../docs/rules-and-skills.md),
  [how a ticket is checked](../docs/checks.md), [what the agent can reach](../docs/safety.md)

## Set up

`get.sh --local` does all of this ([README](../README.md#install)). By hand on a Mac:

```bash
brew install colima docker docker-compose jq gh
mkdir -p ~/.cache/ticket-to-pr
colima start ticket-to-pr --cpu 4 --memory 4 --disk 60 \
  --mount ~/.cache/ticket-to-pr:w --mount ~/.ticket-to-pr/local/egress   # the runner restarts this VM after a reboot
```

Then `gh auth login` and [sign in an agent](../README.md#install). `ticket-to-pr doctor` checks everything and prints each fix.

- **You already run Docker** (Docker Desktop, OrbStack, your own Colima): `get.sh` uses it and makes no VM. That is untested, so run
  `bash ~/.ticket-to-pr/tests/egress-live.sh` once. It stops if that docker does not share the
  [two folders a run needs](#what-the-vm-sees), or if Docker Desktop is installed but not running. To get the runner's own VM
  beside your docker: `TICKET_TO_PR_COLIMA=1 bash ~/.ticket-to-pr/get.sh --local`.
- **Which docker runs use:** the runner's VM if it exists, unless `DOCKER_HOST` is set.
- **`docker compose version` fails:** add `"cliPluginsExtraDirs": ["$(brew --prefix)/lib/docker/cli-plugins"]` to
  `~/.docker/config.json`. `get.sh` writes that file only when you have none.
- **A git worktree** of the repo uses the main checkout's local kit.

**Behind a TLS-inspecting proxy** (Zscaler, Netskope) the image build fails with `curl: (60) SSL certificate problem`. Put
the proxy's root certificate (PEM, ending `.crt`) in `~/.cache/ticket-to-pr/ca/`. The next run rebuilds the image to trust it.
Zscaler's is found in the keychain and added for you. To export another:

```bash
mkdir -p ~/.cache/ticket-to-pr/ca && security find-certificate -a -c "<the root's name>" -p > ~/.cache/ticket-to-pr/ca/proxy-root.crt
```

### What the VM sees

The runner's VM sees two folders, not your home: the run folders (`$TP_HOME`, writable) and the kit's `local/egress` (read-only: the
network proxy and the login relay). Code that got out of its container would find neither your other projects nor your SSH keys.

**A VM made by an older kit** still shares your home. To change it, with no run going, put this in
`~/.colima/ticket-to-pr/colima.yaml` in place of `mounts: []`, with your own paths, then run
`colima stop ticket-to-pr && colima start ticket-to-pr` (this stops every container in that VM):

```yaml
mounts:
  - location: /Users/you/.cache/ticket-to-pr
    writable: true
  - location: /Users/you/.ticket-to-pr/local/egress
    writable: false
```

If `~/.ticket-to-pr` is a link, `location` is the real folder and `mountPoint: /Users/you/.ticket-to-pr/local/egress` goes beside
it. With another `TP_HOME`, or a kit cloned elsewhere, a run stops and names the folder the VM does not share: add it here too.

### On Linux

`get.sh --local` installs no tools. Have these on `PATH`:

| Need | Note |
|---|---|
| Docker 26 or later, with the compose plugin | without sudo: your user in the `docker` group |
| git 2.43 or later | an older one stops the run |
| python3 | needed by every ticket; `doctor` does not check for it |
| jq, gh, curl | `gh auth login` before runs that open PRs |

Keep agent tokens in your environment ([README](../README.md#install)). Behind a corporate proxy set
`TP_UPSTREAM_PROXY=host:port`, and put its root certificate (`.crt`) in `~/.cache/ticket-to-pr/ca`.

## Run tickets

```bash
ticket-to-pr T-001 T-002                 # backlog/T-001-*.md, then backlog/T-002-*.md
ticket-to-pr --agent codex --model gpt-5.6-luna T-002
ticket-to-pr --issue 42                  # GitHub issue 42, as backlog/T-GH42.md
ticket-to-pr --help                      # every command
```

From any folder: `~/.ticket-to-pr/local/run.sh [options] /path/to/repo T-001`.

A ticket is a markdown file with `id`, `title` and `status: ready`. Work starts from the default branch as origin has it, not
from your checkout. Logs and the clone stay in `~/.cache/ticket-to-pr/runs/`.

| Option | What it does |
|---|---|
| `--agent claude\|codex\|copilot\|opencode\|pi\|external` | The agent. Default: `TP_AGENT`, else `claude`. `opencode` and `pi` use a model you serve; `external` waits for an agent or person outside the box ([agents](agents/README.md)). |
| `--model <name>` | Its model. Default: `TP_MODEL`, else the agent's own. |
| `--issue <n>` | Make the open issue a ticket, then run it. See below. |
| `--approve` | Build the plan you reviewed. |
| `--plan-pr` | Put the plan in a draft PR, for a coworker. |
| `--revise`, `--revise-all` | Work the comments on a ticket's PR, or on all of them. |
| `--no-pr` | Stop after the commit. With `--learn`, only print and save. |
| `--no-base-gate` | Skip the check of the default branch: for the ticket that fixes a red one. Each PR says so. |
| `--rebuild` | Rebuild the container image. |
| `--gate-only` | Only run the repo's checks, on what a commit of your working tree would hold (never ignored files). On a branch it judges what the branch changed. |
| `--gate-only --prove` | Then run them once more per language with a failing test planted. `caught`: the checks failed on it, as they should. `NOT CAUGHT` (exit 1): they passed; often the test command names one file or folder. `not tried`: it says why. |
| `--learn` | Open a draft PR with [rules from merged PRs](../docs/rules-and-skills.md#propose-rules-from-merged-prs). `--full` reads the last 300 merges again. |

**Tickets from issues.** `--issue 42` copies the issue's title and text, not its comments or labels, into `backlog/T-GH42.md` with
`Closes #42`. After that it is a normal ticket: `ticket-to-pr --approve T-GH42`. An existing file is used as it is.

- Anyone can open an issue on a public repo. If the author cannot write to the repo, the ticket gets `status: draft` and the
  command stops: read it, then set `status: ready`. An issue you wrote from someone else's text counts as yours.
- Add a `plan:` or `size:` line to the ticket if the repo's defaults don't fit.
- The file is not committed.

### How a run ends

Each ticket ends with one line on the terminal:

| Line | Meaning | Next |
|---|---|---|
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | The plan waits for you, in its folder or in its PR. | [Plan before code](#plan-before-code) |
| `PLANNED` | The plan is in a draft PR (`--plan-pr`). | Comment there, or add the `plan-approved` label; then run the ticket again. |
| `PLAN UNCHANGED` | The plan's PR had new comments, and the plan stayed as it was. | The same as `PLANNED`. |
| `DONE` | The PR is open, as a draft. | Review it, `gh pr ready <n>`, merge. Or comment and `--revise`. |
| `ALREADY BUILT` | The ticket has an open PR. | Review, `--revise`, merge or close it. |
| `ANSWERED` | `--revise` answered your comments without a commit. | Read the reply on the PR. |
| `NO COMMENTS` | `--revise` found nothing new to work on. | Comment on the PR first. |
| `NO CHANGE` | The agent changed no file. Its summary is under the line. | Often the ticket was a question: this is the answer. |
| `NEEDS HUMAN` | The agent would have had to guess. Its reason is under the line. | Make the ticket clearer and run it again. |
| `NOT DONE` | The guard, the gate, the review or the agent stopped it. The line has the reason and the run folder. | Fix the ticket or the cause, run it again. |
| `INTERRUPTED` | Ctrl-C, a closed terminal or `kill`. | Run it again. |
| `BASE GATE FAILED` | The repo's checks fail on the default branch. No agent ran. | Fix that first. |

The command exits 0 when every ticket ended `DONE`, `ANSWERED`, `ALREADY BUILT` or with a plan waiting. What is in the run folder:
[records](../docs/checks.md#records-of-a-run).

## Plan before code

Medium and hard tickets are planned first; easy ones are not. The agent writes research, a design discussion with open questions and an
outline of phases to `.ticket-to-pr/plans/<id>/`, and stops. That folder is ignored by git: a code PR never carries a plan.

1. Read the plan. `summary.md` first, then the questions in the design discussion.
2. Choose one:
   - edit the plan files, then `ticket-to-pr --approve T-001`;
   - write what to change in `feedback.md` there, then `ticket-to-pr T-001`: the plan is rewritten and waits again;
   - write your decisions in `feedback.md`, then `--approve`: the build follows `feedback.md` over the plan.

The folder's `REVIEW.md` lists the same steps. After the build, `built.md` names the PR.

| `plan:` in the ticket | What happens |
|---|---|
| no line | `TP_PLAN` for the ticket's `size:` decides: by default `skip` for easy, `review` for medium and hard |
| `review` | the plan waits for you |
| `auto` | built at once, unless the plan touches a path in `.ticket-to-pr/plan-paths` (one glob a line, such as `migrations/*`; `*` also matches `/`) |
| `skip` | no plan |

- A plan that changes a [protected path](../docs/safety.md#what-the-guard-refuses-and-names) is never built, `--approve` or not. The
  run ends `NOT DONE` and a person makes that change.
- After an approved build, the PR names files the change touches that the plan's `plan-files` list does not (at most 10, without tests
  and lockfiles). If you edit the plan, edit that list too.
- The runner keeps only plain `*.md` files in a plan folder and says what it removed. It stops if `.ticket-to-pr`, its `plans`
  folder or a plan's folder is a link.
- Copilot's free plan has about 50 premium requests a month, and planning doubles them: use `plan: skip` on small tickets.
  It takes no `--model` but `auto`, so set none.

**A plan in a PR.** `ticket-to-pr --plan-pr T-001` opens a draft PR with the plan. Only people who can write to the repo count. Then
run `ticket-to-pr T-001` again:

| On the draft PR | The next run |
|---|---|
| new comments | revises the plan, pushes it and comments |
| the label `plan-approved` | builds on the same branch, takes the plan files off it, and treats the comments as decisions |
| nothing new | says the plan is waiting |
| code already there | says so and stops: merge or close the PR first |

Private repos on GitHub Free have no draft PRs: the run stops there and says so. `TP_PR_READY=1` opens PRs ready instead
([read this first](../docs/github-actions.md#ci-and-drafts)).

## Revise a PR

Comment on the ticket's PR (on lines, in a review, or below it), then `ticket-to-pr --revise T-001`.

- **The agent gets** the PR's code, new comments from people who can write to the repo, and failed GitHub Actions jobs with the end of
  their logs (5 jobs at most). A bot's review does not reach it: quote what you want done. A failed check or a conflict alone is enough to run.
- **The whole PR is checked again**, as a first build is. Commits you pushed stay, and are judged too.
- **It pushes one commit**, never a force-push, updates the PR's text and replies to each comment. The PR goes back to a draft unless
  `TP_PR_READY=1`.
- **If the default branch has moved**, the run merges it in. The agent resolves conflicts, and the reply lists files where one side
  deleted, renamed or replaced something: look there. A conflict marker left in a file is refused. If nothing of the PR is left
  after the merge, the reply says so and you can close it.
- **If it stops** (`NOT DONE`), the PR is as it was, and the next `--revise` reads the same comments. Finish a PR by hand if a person
  changed a protected file on it, or if a submodule clashes with a link.
- It needs the ticket's one open PR and a ticket that still says `status: ready` on the default branch. It does not go with
  `--approve`, `--plan-pr`, `--no-pr` or `TP_BEST_OF`.

## Revise every waiting PR

`ticket-to-pr --revise-all` runs `--revise` on each of your open ticket PRs that has a new comment or a new failed check. When nothing
waits it starts no agent, so cron can call it:

```text
PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
*/15 * * * * cd ~/src/my-repo && ~/.local/bin/ticket-to-pr --revise-all >> ~/.cache/ticket-to-pr/revise-all.log 2>&1
```

- **At most 3 rounds a PR,** failed ones included. Then it leaves the PR to you; `--revise` by hand still works. The count is kept on this
  machine (`~/.cache/ticket-to-pr/revise/`), so run it from one machine only.
- **Nothing is tried twice.** A comment, or a job that fails with the same lines, gets one round. Any comment starts one, "looks good" too,
  so put comments that belong together in one review.
- **A red default branch** is reported and left, until the branch changes or an hour has passed.
- **Not counted as a failure:** a job GitHub did not start (billing), another app's check, a job that passed in a later run.
- **Left to you:** a PR whose ticket is not in `backlog/` with `status: ready`, a ticket with several open PRs, a conflict alone.
- It does nothing while another ticket of the repo is being worked on.
- If cron cannot read your keychain (`gh` or the agent says it is not signed in), run the same line from a LaunchAgent.

## Status

`ticket-to-pr status` covers every repo on the machine and starts nothing:

| It shows | Until |
|---|---|
| `RUNNING`: the minutes so far and the log being written | the run ends |
| a plan to read, with the command that builds it | it is built |
| an open PR: draft or ready, `CI failed`, `CI did not start (GitHub billing)`, or a conflict with the default branch | it is merged or closed |
| any other ending, with the reason | the ticket runs again, or is no longer `status: ready` |

A failed retry leaves the open PR in the list. A successful `--no-pr` run is not listed.

## History and old runs

```bash
ticket-to-pr history | jq 'select(.id == "T-001") | {run, state, base, gate_ok, red_on_base, red_proof, commit, url}'
ticket-to-pr clean                       # remove run folders unchanged for 14 days, and Docker leftovers
ticket-to-pr clean --older-than 3d       # sooner (0d: all)
ticket-to-pr prune --days 30 --check     # only run folders; --check lists them and removes nothing
```

`history` prints one JSON object per run, failed starts included. A record with no final state may still be running: `status` knows.
`clean` and `prune` remove logs and clones, which may hold unfinished work, but keep the record in `$TP_HOME/history/` (paths, titles, messages, PR links) until you delete it.
A run with a publication still pending is kept.

## Retry after an interruption

Run the same ticket again. If its PR is already open, the run links it. If the run stopped between the push and the PR, the next one opens
the PR for the pushed commit, or builds again when neither branch nor PR exists.

- **It stops when it cannot be sure:** the branch or the PR text changed, or more than one PR fits. The message names the record in
  `$TP_HOME/publishing/`: look at the branch and the record before you delete it. If a PR was merged or closed since, delete the record
  to build again.
- **It says `Recovered` and names a saved plan:** compare that plan with the PR before you approve another build.
- **One run per ticket:** a second run of the same ticket on this machine ends `NOT DONE` and names the lock. `lsof <file>` shows
  what holds it. Publishing is one at a time per ticket name, and waits up to five minutes.
- **The lock is local.** Two machines, or a machine and Actions, can still build the same ticket twice.

## Tests that need keys

Tests that need real API keys never run in a ticket. After you have read a PR's diff: [live.sh](../docs/safety.md#tests-that-need-keys).

## Settings

Every setting, and the files that hold them: [docs/settings.md](../docs/settings.md).
