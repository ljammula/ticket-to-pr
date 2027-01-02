# The Mac runner

`run.sh` works your tickets on your Mac, one at a time, and opens a PR for each that passes the repo's gate
(flow: [README](../README.md)). Use it when Actions or repo secrets are not an option.

## Set up

`get.sh --local` does this ([README](../README.md#install)). By hand, then [sign in an
agent](../README.md#sign-in-an-agent-once-per-mac):

```bash
brew install colima docker docker-compose jq gh
mkdir -p ~/.cache/ticket-to-pr
colima start ticket-to-pr --cpu 4 --memory 4 --disk 60 \
  --mount ~/.cache/ticket-to-pr:w --mount ~/.ticket-to-pr/local/egress   # run.sh restarts this VM after a reboot
```

Homebrew's `docker-compose` is a CLI plugin: if `docker compose version` fails, add
`"cliPluginsExtraDirs": ["$(brew --prefix)/lib/docker/cli-plugins"]` to `~/.docker/config.json` (doctor checks it).
Sign in with `gh auth login` unless you only run `--no-pr`; a run checks both at the start.

**Behind a TLS-inspecting proxy** (Zscaler, Netskope) the image build fails with `curl: (60) SSL certificate
problem`. Put the proxy's root certificate (PEM, ending `.crt`) in `~/.cache/ticket-to-pr/ca/`; the next run
rebuilds the image to trust it, with TLS checks on. For Zscaler the first run finds its root in the keychain and
does this itself. To export another:

```bash
mkdir -p ~/.cache/ticket-to-pr/ca && security find-certificate -a -c "<the root's name>" -p > ~/.cache/ticket-to-pr/ca/proxy-root.crt
```

Optional repo files: `.ticket-to-pr/compose.yml`, `env`, `plan-paths`, `secrets` and `scripts/check-live.sh`
([INSTALL.md step 2](../INSTALL.md#2-make-scriptschecksh-the-repos-real-gate)), `flaky-tests`
([step 3](../INSTALL.md#3-prove-the-gate-passes)), `config` ([Settings files](#settings-files)), `allow-hosts`
([The network lock](#the-network-lock)) and `test-cmd` ([Red on base](#red-on-base)). The agent cannot change them.

**What `get.sh --local` does on a Mac.** It installs docker-compose, jq and gh if missing, and writes
`~/.docker/config.json` if you have none, so docker finds Homebrew's compose (with one, it prints the line to
add). When no docker answers it installs colima and docker and creates the runner's VM (`colima start
ticket-to-pr`), except that an installed but stopped Docker Desktop stops it: start Desktop and run it again
(`TICKET_TO_PR_COLIMA=1` makes the VM anyway). A docker that answers (Docker Desktop, OrbStack, a colima VM of yours) is
used as it is, untested: check the network lock there with `bash ~/.ticket-to-pr/tests/egress-live.sh`. If it does not
share [the two folders a run needs](#what-the-vm-sees), `get.sh` stops; if it shares more, it says so. In both cases
`TICKET_TO_PR_COLIMA=1 bash ~/.ticket-to-pr/get.sh --local` makes the runner's VM beside it, and yours stays the active
docker. `ticket-to-pr doctor` checks the same. Once the runner's VM
exists, runs use it whenever `DOCKER_HOST` is unset, even if another docker answers. With `--local` the kit stays
in `.ticket-to-pr/kit/` (ignored through `.git/info/exclude`; nothing is committed, no install PR; a git worktree
of the repo uses the main checkout's); `--commit` puts it in the repo to share, as Actions does.

### What the VM sees

Colima shares your whole home folder with a VM, writable, unless told otherwise. The runner's VM gets two folders:
the run folders (`$TP_HOME`, writable) and the kit's `local/egress` (read-only, the network proxy and the login
relay). Code that got out of its container would then find neither your other projects nor your SSH keys; it could
still change the run folders. Colima keeps the choice when the VM restarts.

**A VM made before this** still shares your home; `get.sh` does not change it. With no run going, put this in
`~/.colima/ticket-to-pr/colima.yaml` in place of `mounts: []`, with your own paths, then run
`colima stop ticket-to-pr && colima start ticket-to-pr` (this stops every container in that VM):

```yaml
mounts:
  - location: /Users/you/.cache/ticket-to-pr
    writable: true
  - location: /Users/you/.ticket-to-pr/local/egress
    writable: false
```

If `~/.ticket-to-pr` is a link, `location` is the real folder and `mountPoint: /Users/you/.ticket-to-pr/local/egress`
goes beside it. A run that uses another `TP_HOME`, or a kit cloned elsewhere (to change the kit, say), stops and names the folder
the VM does not share: add it under `mounts:` in the same way.

### On Linux

`get.sh --local` installs nothing for you. Have on `PATH`:

| Need | Note |
|---|---|
| Docker 26 or later, with the compose plugin | reachable without sudo: your user in the `docker` group |
| git 2.43 or later | an older one stops the run: it cannot read `.gitattributes` from the base commit |
| python3 | a run that opens PRs locks its ticket with it; without it the ticket ends `NOT DONE` |
| jq, gh, curl | `gh auth login` before runs that open PRs |

There is no keychain the runner reads: keep agent tokens in your environment ([sign
in](../README.md#sign-in-an-agent-once-per-mac)). Behind a corporate proxy set `TP_UPSTREAM_PROXY=host:port`, and
put its root certificate (`.crt`) in `$TP_HOME/ca` (default `~/.cache/ticket-to-pr/ca`) so the boxes trust it.

## Copilot through a GitHub App

Use this when your org does not allow personal access tokens. A GitHub App with no permissions gives
Copilot a token (`ghu_...`) that can use Copilot and nothing else: it cannot read private code, push or
create anything. It is not a personal access token, and Copilot still signs in normally, so your org's
Copilot policies apply. Takes about five minutes, once per Mac.

**1. Register the app** (do not install it anywhere afterwards). The runner refuses a token from an app installed on any account or organization, and any Copilot token GitHub lets read your SSH keys: either could act on your repos from the box.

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
- What enters the box: only the 8-hour token, as `COPILOT_GITHUB_TOKEN`, as with a fine-grained token.
  The refresh token and client id stay in the keychain; the renewal and the device flow
  (`github.com/login/...`) run on this Mac. The box's network lock lets the agent reach only
  `api.githubcopilot.com`, `*.githubcopilot.com` and `api.github.com` (`AGENT_HOSTS` in `agents/copilot.sh`),
  the same hosts as a token: never `github.com`.
- macOS only: the sign-in keeps its tokens in the keychain (`login` refuses elsewhere). On Linux use a
  fine-grained token with only **Copilot Requests** as `COPILOT_GITHUB_TOKEN` (steps: top of `agents/copilot.sh`);
  `doctor` names only that way there.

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
ticket-to-pr --issue 42                  # GitHub issue #42 as a ticket, backlog/T-GH42.md, then run
ticket-to-pr --gate-only                 # just the gate
ticket-to-pr history                     # one JSON object per run, including archived records
ticket-to-pr status                      # what is running and what waits for you, over all repos
ticket-to-pr clean --older-than 14d      # remove run folders not changed for 14 days (the default; 0d: all), and Docker leftovers of ended runs
ticket-to-pr prune --days 30 [--check]   # run folders only, older than 30 days, naming each (--check: only list them)
ticket-to-pr login --agent copilot <client id>   # Copilot through a GitHub App, not a token (above)
```

A ticket is its id or its file: markdown with `status: ready`. `--issue 42` writes one from the open issue #42 of the repo:
its title and text (not its comments or labels), `status: ready` and `Closes #42`. From there it is a ticket like any other: `ticket-to-pr --approve T-GH42`,
`--revise T-GH42`. Its plan and size are the repo's defaults, whatever the issue says; add a `plan:` or `size:` line to change them.
A ticket already there is used as it is, never written again. Anyone can open an issue on a public repo, so one by a person who cannot
write to the repo becomes `status: draft` and the command stops: read it, and set `status: ready` to run it. An issue you made
from someone else's text (a discussion, a forwarded report) counts as yours: read it first. In the PR the issue's text is quoted as plain text, by this runner only:
Actions puts a committed ticket's "How we'll know it worked" in the PR as it is. The file is not committed; commit it if your repo keeps its tickets.

A run needs git 2.43 or later, `jq`, and `gh` (signed in) unless
`--no-pr` (`--issue` always needs it): it stops at the start without them. Unless `--no-pr`, it needs `python3` too, for the
[ticket's lock](#retry-after-an-interruption); `doctor` does not check for it. `ticket-to-pr doctor` checks the Mac and the repo,
and the agent and reviewer a run there would use (from the same flags, shell and [settings files](#settings-files)),
and changes nothing, except renewing a Copilot app sign-in that has expired. The command `ticket-to-pr` is put in `~/.local/bin` by `get.sh --local`. From any folder: `~/.ticket-to-pr/local/run.sh [options] /path/to/repo T-001`.

| Option | What it does |
|---|---|
| `--agent claude\|codex\|copilot\|opencode\|pi\|external` | Default `TP_AGENT` (your shell, then the [settings files](#settings-files)), else `claude`. `opencode` and `pi` drive a model you serve yourself; `external`, an agent outside the box (see below). Add one: [agents/README.md](agents/README.md). |
| `--model <name>` | Default `TP_MODEL` (your shell, then the settings files), else the agent's own. A name the agent does not offer fails the ticket. |
| `--learn` | Open a draft PR for [rules from merged PRs](#propose-rules-from-merged-prs). |
| `--full` | With `--learn` only, revisit the last 300 merges. |
| `--no-pr` | Stop after the ticket commit. With `--learn`, print and save proposals only. Neither pushes. |
| `--no-base-gate` | Skip the base gate (below; or `TP_BASE_GATE=off`): for a ticket that makes a red default branch pass. A `TP-NOTE` line and a note in each PR's warnings say so; each ticket's own gate still runs. |
| `TP_PR_READY=1` | Open PRs ready for review rather than as drafts (see [CI and drafts](#ci-and-drafts)). |
| `--approve` | Build a plan you reviewed. |
| `--plan-pr` | Put the plan in a draft PR for a coworker (planned even where the ticket or `TP_PLAN` would skip it). |
| `--revise` | Give the agent the review comments on the ticket's open PR ([Revise a PR](#revise-a-pr)). |
| `--revise-all` | The same for each of your open ticket PRs in the repo with a new comment or failed check, for cron ([Revise every waiting PR](#revise-every-waiting-pr)). |
| `--rebuild` | Rebuild the container image, after a kit update. |
| `--days N` | With `prune`: remove run folders (clone and logs) older than N days. Required, no default. |
| `--check` | With `prune`, `update` or `uninstall`: list what would change, change nothing. |
| `--gate-only` | Run the gate on what a commit of the working tree would hold (never files git ignores, such as `.env`), with the repo's services. In a push (the pre-push hook) it judges the commit instead: a repair that is not committed does not hide a failure. On a branch other than origin's default it compares with where the branch left it (the merge-base, after a fetch), so the pushed commits are judged, as the pre-push hook needs; the default branch itself too (in sync with origin it is `HEAD`). With a remote but no base (no `origin`, an empty origin, no common history, a shallow clone) everything counts as new, and the last line names the way out; only a repository with no remote at all compares with `HEAD`, except in a push (the hook sets `TP_PUSH`), where all is new. Its last line says what it compared with. A pre-push hook that is already installed stays as it is: delete `.git/hooks/pre-push` and run `install.sh --hook` again for the new one. It judges the checked-out branch: a push of another one is not judged. Separate from the base gate below. |
| `--gate-only --prove` | After a passing gate, show that it can fail: it runs once more for each language the repo has (Go, Python, JavaScript or TypeScript), with one failing test planted beside yours, written for `go test`, pytest, Jest, Vitest or `node --test`. `caught` means that the gate failed and the test really ran. `NOT CAUGHT` (exit 1) means that the gate passed: often a test command that names one file or folder. `not tried` says why, such as a gate that stopped at lint before the tests. No model, and your checkout stays as it is |

### Revise a PR

Comment on the ticket's PR (on lines, in a review, or below it), then `ticket-to-pr --revise T-001`.

- **What the agent gets:** the PR's code and the comments since the last revision, only from people who can write to
  the repo. A bot's review does not reach it: quote what you want done. Also each failed GitHub Actions job of the PR,
  with the end of its failing step's log and the failures named further up in it (5 jobs at most, the rest by name), once no job is still running. A failed check alone is enough to run.
- **What is checked:** the whole PR again, as a first build is: the guard, the gate with its retry, red on base, the
  cross-model review when it is on. Commits you pushed to the branch stay, and are judged too.
- **What it changes:** one commit on the PR's branch (never a force-push), the PR's body with this run's facts, and a
  reply that says what was done for each comment, or answers it (`ANSWERED`: an answer and no commit). The PR goes back to a draft unless `TP_PR_READY=1`.
- **When the default branch has moved:** the revision merges it into the PR, as a merge commit on top (a plain push,
  never a rebase or force-push); the merge itself runs none of your git config's merge drivers, and your filters (Git LFS,
  encryption) run on the files as everywhere else, by the attributes of the base (git 2.43 or later reads them from a
  commit, `attr.tree`; the PR's own `.gitattributes` is a protected path, and refused). Without
  conflicts the runner merges; with them the agent gets the conflicted files, with their markers, and the
  prompt asks it to keep what both sides meant. A marker (`<<<<<<<`, `>>>>>>>`, of any length) left in a file that conflicted, or a `=======` line left alone in one that had
  markers, refuses the change, like a guard refusal (one retry). The guard, gate, red on base and review then judge the change against the new base, so
  nothing from the default branch counts as the agent's, and the PR's diff on GitHub holds only the ticket's change.
  A file that conflicts with no marker (one side deleted what the other changed, a binary file, a link) is named to
  the agent with what each side did (kept, deleted, added a file, link or folder, renamed to), and the PR's reply lists it, so the reader looks there.
  A file git makes up for such a clash (`f~refs_tp_pr`) is never given to the agent nor pushed. A file really named like that, in a folder the other side renamed, is kept: only a name whose `f` is there too (or that git made in a pair) is dropped. A link against a submodule ends `NOT DONE`: a person has to finish the PR. A fixture folder of the default
  branch that git takes for a repository (`HEAD` and `refs`) is not the box's, unless the agent adds or changes one.
  When the agent resolves every conflict to the default branch's own version, the PR has nothing left to add: the last line
  and the reply say so, and a person can close it (nothing is pushed).
  A conflict alone, with no new comment, is enough to run.
- **A PR that conflicts:** a run that ends with a PR that conflicts with the default branch (it moved while the run
  worked) says so in its last line, best of N's too (`CONFLICTS with main ...`, with the files) and at the top of the PR's warnings;
  `--revise` then merges it in.
- **When it stops** (`NOT DONE`): the PR is as it was, and the next `--revise` reads the same comments.
  A PR where a person changed a protected file stops at the guard: finish that one by hand.
- It takes the ticket's one open PR, a built plan PR included, and does not go with `--approve`, `--plan-pr`,
  `--no-pr` or `TP_BEST_OF`. The ticket file still has to say `status: ready` on the default branch.

### Revise every waiting PR

`ticket-to-pr --revise-all` looks once at your open ticket PRs in the repo and runs `--revise` on each that has a new
comment (from people who can write to the repo) or a new failed check. When nothing waits it starts no box and no agent, so cron can call it:

```text
PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
*/15 * * * * cd ~/src/my-repo && ~/.local/bin/ticket-to-pr --revise-all >> ~/.cache/ticket-to-pr/revise-all.log 2>&1
```

- **At most 3 rounds a PR.** A round counts when it starts, so one that fails or is killed counts too (not one whose agent never started because its sign-in had ended). After 3 it says so
  and leaves the PR to you; `--revise` by hand still works and is not counted. The count is on this machine, in
  `~/.cache/ticket-to-pr/revise/` (`clean` and `prune` leave it): run it from one machine only.
- **Nothing is tried twice.** A comment, or a job that fails the same way (the same lines name a failure; numbers, times and ids aside), gets one
  round. If that round fails, `ticket-to-pr status` shows it. Put comments that belong together in one review, so that they are one round.
  Any comment starts one, a "looks good" or an `@claude` one too.
  The match is by the log's text: now and then a new failure looks like an old one and waits for you, or a random id in
  the log makes an old one look new. The 3 rounds bound that.
- **A red default branch** is said and left: its gate is not run again until the branch changes or an hour has passed (`--revise` by hand runs it).
- **Two calls at once:** a call does nothing while a ticket of the repo is being worked on, and the ticket's lock
  ([Retry after an interruption](#retry-after-an-interruption)) keeps it to one run a PR, `--revise` by hand included.
- **Not a failure to fix:** a job GitHub did not start (billing), another app's check, a job that a later run passed.
- **Left to you:** a PR whose ticket is not in `backlog/` with `status: ready`, a ticket with several open PRs, a conflict alone.
- If cron cannot read your keychain (`gh` or the agent then says that it is not signed in), run the same line from a LaunchAgent.

### Status

`ticket-to-pr status` shows live runs, open PRs and the latest result for each ticket. A failed retry leaves the open PR visible.

| It shows | Until |
|---|---|
| Under `RUNNING`: the minutes so far and the log being written | the run ends |
| A plan to read, with the command that builds it | it is built |
| A PR (draft or ready, `CI failed` when a check did, `CI did not start (GitHub billing)` when every failed check's annotation says GitHub kept the job from starting for billing, `conflicts with the default branch` with the files the run recorded when GitHub says so), read with `gh` | it is merged or closed |
| Any other end (`not done`, `needs human`, `no change`, `interrupted`, `stopped`), with the reason | the ticket runs again, or is no longer `status: ready` |

A successful `--no-pr` run leaves the inbox. Use `ticket-to-pr history` to read all recorded runs
as JSON Lines, including failed starts. After the command resolves the ticket files, it records each one
before sign-in checks, Docker and the base gate. A run interrupted by Ctrl-C, a closed terminal or `kill` records `interrupted`, or, during the sign-in and Docker checks, `not-done` with the step it stopped at. A record without a final state may be running or killed.
Use `status` to check liveness. A waiting plan is a successful handoff and can exit zero.

```bash
ticket-to-pr history | jq 'select(.id == "T-001") | {run, state, base, gate_ok, red_on_base, red_proof, commit, url}'
```

`clean` and `prune` archive status.tsv in `$TP_HOME/history/`. These local records include paths,
titles, messages and PR links. They stay until you delete them. Logs and clones go away, except when
a pending publication still needs the run. The default home is `~/.cache/ticket-to-pr`.

### Retry after an interruption

Run the same ticket again. A local lock covers each remote (its push URL as git gives it) and ticket filename slug in this
runner home. A matching open build PR is linked instead of building again. Use `--revise`
to work its comments. A second, short lock makes publishing one at a time on this machine, named by the ticket's slug alone and held over the
claim, the push and `gh pr create`: two clones of one remote, however their URLs are written, publish one after the other
(the second sees the first's PR and stops), and two repositories with a ticket of the same name wait a few seconds for each
other. It waits up to five minutes (said once), then ends NOT DONE. The code is in `local/lib/publish.sh`.

For a new build PR, the runner records the branch, commit and PR body hash (the claim, a file in
`$TP_HOME/publishing/`) before push. If publication stops, the next run checks GitHub and the remote. It can link
a matching open PR, open the PR for the verified pushed commit using the original body (a draft, or ready with
`TP_PR_READY=1`, as a build does), or rebuild if neither branch nor PR exists. A changed head, altered body or
ambiguous PR stops recovery, and so does a claim that lacks a field: the message names the file. A PR merged or
closed since says to delete the claim to build again. Inspect the named branch and record before clearing a
pending publication. If recovery reports a saved plan, check it against the PR before approving any further build.

A run that cannot take the lock ends NOT DONE with a reason: the lock held (another run, or a program of a run that
ended with `kill -9`, which keeps it until it ends: `lsof <file>`), no `python3` on `PATH`, or a lock file or folder
that cannot be created or opened (the message names it).

The lock is local. Separate machines and Actions can still race. Plan-only PRs and updates to existing PRs
use their own flows.

### Settings files

The agent, the model, planning, the [cross-model review](#cross-model-review), box memory and a few limits can live in files, so you do
not keep shell exports per repo. Each setting comes from the first of:

1. a flag: `--agent`, `--model`;
2. your shell (`export TP_MODEL=...`; a variable set there, even empty, wins);
3. the repo's `.ticket-to-pr/config` (in your checkout);
4. your own `~/.config/ticket-to-pr/config` (`$XDG_CONFIG_HOME` if set), for every repo on this machine;
5. the default.

```text
# ~/.config/ticket-to-pr/config: every repo builds with Claude Sonnet, and Codex reviews
TP_AGENT=claude
TP_MODEL=sonnet
TP_REVIEW_AGENT=codex
TP_REVIEW_MODEL=gpt-6-luna
```

One `KEY=value` a line; `#` starts a comment. `install.sh` writes both files with every setting commented out
(yours once, when it is missing; with `--local`) and never replaces either, so a repo follows your file until a
line in its own says otherwise. Each run of tickets starts by printing what it chose and where from:

```text
agent: claude (from global config)
model: sonnet (from global config)
review agent: codex (from repo config)
review model: gpt-6-luna (from global config)
review block: high (default)
```

Which settings the files take, and which depend on the ticket's size (`<KEY>_EASY`, `_MEDIUM`, `_HARD`), is in
the one table under [Settings](#settings). Each value is a plain word (letters, digits, `. _ : / -`); anything
else stops the run, naming the line. What loosens the box (`TP_EGRESS`, `TP_LOGIN_RELAY`,
`TP_UPSTREAM_PROXY`, the caches, `TP_PR_READY`, `TP_IMAGE`, `TP_CA_DIR`, `TP_HOME`) stays a shell setting on your
machine: a committed file must not switch off the lock for everyone who runs the repo. Never put a secret in
either file: the repo's may be committed, and the agent's box can read it. The agent cannot change the repo's
file: the guard refuses any change under `.ticket-to-pr/`. One resolver reads them all (`local/lib/config.sh`):
a new setting is one line in its `CONFIG` list. Actions does not read these files (its workflow inputs do this job).

A run works on the default branch as origin has it, not your checkout; its logs and clone stay in
`~/.cache/ticket-to-pr/runs/`. The clone holds that branch's history and the tags in it (for a repo that versions
from git tags) only: no other branch or tag, stash or commit a reset dropped from your checkout reaches the box.
`--gate-only` builds its checkout the same way, from your checkout's `HEAD`, so it proves what tickets will see. Each ticket ends with one line:

```text
PLAN READY T-001: it needs your review (every plan waits for your review unless the ticket says plan: auto, or TP_PLAN does)
DONE T-001 in 12 min: https://github.com/<owner>/<repo>/pull/42 (a draft: read it, then mark it ready with gh pr ready 42 or its Ready for review button)
NOT DONE T-001 after 19 min: gate failed. Work kept in ~/.cache/ticket-to-pr/runs/<run>
NOT DONE T-001 after 9 min: the gate could not judge the change (so no second attempt): it was killed (exit 137): out of memory ...
NO CHANGE T-001 after 2 min: the agent changed no file, so there is no PR. Its summary (perhaps the answer to a question):
INTERRUPTED T-001: the run was interrupted (Ctrl-C, a closed terminal or kill). Its folder: ~/.cache/ticket-to-pr/runs/<run>
NEEDS HUMAN T-001 after 3 min: the agent stopped without a change and asks a person to decide, so there is no PR. Its reason:
```

A ticket that is really a question ends in `NO CHANGE`, with the agent's summary printed under it. A ticket the
agent cannot do without guessing (unclear, contradicting the code or its tests, or needing a protected path) ends in
`NEEDS HUMAN`, with the reason it wrote in `.ticket-needs-human.md`: no guard, gate or retry runs, and
`result.tsv` records `fail:needs-human`. An agent that exits with an error (a usage limit, a lost sign-in) or runs past
`TP_AGENT_TIMEOUT` did not finish, whatever it left: the ticket ends `NOT DONE` with the agent's own error, with no gate, retry or PR,
and `result.tsv` records `fail:agent`; the work is kept. When the
guard refuses a change or the gate fails it, the agent gets the reasons (the guard's, or the end of the gate's
log) and one more attempt. While a failed gate leaves another attempt, the agent's own run of
`scripts/check.sh` gets `TICKET_AUTHOR_CHECK=quick` (the Go gate then tests only the changed packages); after a
failed gate, on the last attempt and in a review's fix round it is the full check, and the gate that judges the
change always is. A gate that had a process killed for memory (the
box's own count, whatever the exit code), hit a host the network lock refused or ran past `TP_GATE_TIMEOUT` could not judge the change: the
run stops there, names the cause, and spends no second attempt. The time limit alone is different when the gate on the
base took at most half of it: then the change is what makes the checks run on (it never ends, or fails and is run again), and the agent gets the end of the log, told that
the checks did not end, and its other attempt. With the base gate off, how long the base takes is not known, and the run stops. A host your own `TP_UPSTREAM_PROXY` refused
(the lock allowed it) is named apart, as your proxy's refusal: `allow-hosts` will not help there. A refused host does not excuse a failure the
gate judged (a test that ran and failed, a check that passes on the base and fails with the change): that one
is the change's. Nor does a memory kill excuse a test that ran and failed. Each gate attempt's log is kept (`gate-1.log`, `gate-2.log`; `gate.log` is the last one's). Each run's `result.tsv` records `first_attempt` (what stopped the first attempt: `guard`,
`gate`, `infra`, `needs-human`, `agent`, or `pass`), its time in `minutes` (rounded up) and in `seconds`, and `gate_logs`. It also records model spend where the agent's CLI reports it (`cost_usd`, `tokens_in`, `tokens_out`, `tokens_cache_read`, `tokens_cache_write`, `cost_sessions` as "k of n" sessions reported, else `not reported`); `cost.tsv` holds one row per agent session (plan, build attempts) and the PR's details section has one "Model spend" line. A plan you reviewed was made in an earlier run: its sessions (and its revisions') are kept in the plan folder's `cost.tsv` and start the build's, marked `saved:`, so the ticket's figures cover its planning; each build session of that plan is added there too, so a build that ends `NOT DONE` and is run again still counts every attempt; the run's last line counts only the sessions it ran. A session with no figures says why: stopped at its time limit or killed before the CLI printed them (`ended`), a CLI that printed none (`no`), or an agent whose plug-in reads none, such as `external` (`none`: not recorded). It is bookkeeping only: there is no spend limit, and the box writes the figures, so treat them as the agent's own report. It also says what made the run: `model` and `review_model` (as set, else `default`; `none` when no review is on), `models_used` and `review_models_used` (at most 3, where the CLI names them: `claude`'s does; else `unknown`), `kit` (the kit's commit, with `-dirty` when its files have changes), `image` and `image_id`. Your own `TP_IMAGE`, and a model name that may hold an account or a path, read `custom`. Ctrl-C, a closed terminal or `kill` stops a
run cleanly: its containers, network, services and cache volumes go, the agent's sign-in is removed from the
box's home (nothing the box wrote is ever copied back to this Mac: if Codex, run without the login relay, refreshed its sign-in inside the
box, the run says so, and `codex login` signs this Mac in again), and the work folder stays. A nested `.git` the
box left in the work folder (where your `git status` would run its config) is removed after each box, even from a
folder it made read-only; if one cannot be removed, the ticket stops, nothing is pushed, and the work folder goes.
So does a folder git may take for a repository with no `.git` at all (`HEAD` with `refs`, `objects`,
`commondir` or `gitdir` beside it, any case: `commondir` names another folder holding the rest), unless
it is the repo's own, unchanged; a plan folder holding one is not copied to `.ticket-to-pr/plans/`.
Four checks compare names as a Mac's disk does (`.gitattributes`; `HEAD`, `refs`, `objects`, `commondir` and `gitdir` of a folder shaped like a repository; a plan's protected paths; `agents.md` in a plan folder): after U+017F (long s) is read as `s` and U+212A (the Kelvin sign) as `k`, so `.gitattributeſ` is refused as `.gitattributes` is. Any other name with those letters is allowed.

**Names the guard compares.** A Mac's disk takes names that differ in letter case for one file, so the guard compares folded names (`fold_name` in `local/lib/guard.sh`): A-Z as a-z, U+017F (long s) as `s`, U+212A (Kelvin sign) as `k`, the ligatures U+FB00 as `ff`, U+FB01 as `fi`, U+FB02 as `fl`, U+FB03 as `ffi`, U+FB04 as `ffl`, U+FB05 and U+FB06 as `st`, and U+00DF and U+1E9E as `ss` (each looked up on the disk). Nothing else is folded. The protected paths, `.gitmodules` and a `.gitattributes` are read this way, so `claude.md`, `.Claude/x` and `Makeﬁle` are refused, `docs/Scripts.md` is not, and the refusal names the path as written. The checks use no temp file: where a step cannot run, the guard refuses and says so, it never reads that as "nothing protected".

**A disk that ignores case.** A Mac's disk takes `c` and `C` for one name, the box's own `/` does not, and a tool that finds
out by looking for its own path in other letters (tsc, some tests) would be told wrong. On such a disk the box shows `/work`
at `/WORK` too, read-only. The answer is for `/work` alone: a tool run from the home still gets the wrong one, and `/tmp` and
`/cache`, on the box's own disk, do tell `c` from `C`. A check for wrong-case imports (eslint's, for one) can now fail on a Mac where it wrongly passed.

**The real `.git`.** A box gets a throwaway copy of the git directory; the real one is never inside the folder it sees. A ticket's is kept
beside the work folder. Every other checkout's (the gate's, `--gate-only`, a review, `live.sh`) waits beside the box's home (`<home>.away`) and is back when the box
ends. A box that was cut off, such as by Ctrl-C, leaves it there, and the next box on that checkout refuses to start. On a Mac a box can still change the
one-line `.git` file that points to a ticket's git directory; the runner writes it again after each box, before its own git reads it.

**Temp files and git glitches.** `/work`, the home and `/tp-git` are folders of the Mac, and under Colima git there now and then
cannot read an object it has just written (`loose object ... is corrupt`, `... is not a valid object`). So every box gets
`TMPDIR=/tmp` and, with no cache volume, `XDG_CACHE_HOME=/tmp/xdg`: the container's own disk, gone with the box. The repo's `.ticket-to-pr/env`
(or an `-e`) wins. The home stays on the Mac: the agent's session files and sign-in outlive the box. A gate (also `--gate-only` and the
base gate) whose log has one of those two messages runs once more by itself, on a fresh tree, home, cache and services (not after the time limit, a kill or a memory kill). The PR says so
(`TP-NOTE`), it does not use up one of the agent's attempts, and a second failure counts as any gate failure.

**What the gate judges.** Each gate run, and red on base, gets a fresh checkout of exactly the tree the PR will
commit (HEAD at the base commit, so lint judges only the change; the index holds the change, as if staged, so a
repo check that lists files with `git ls-files` sees the files it adds), a fresh home and a fresh cache volume. Files
git ignores in the agent's folder (a `.venv`, a module under an ignored `build/`) never reach the gate, and a
nested git repo the agent adds loses its `.git` before this Mac's git looks: its files are plain files of the
change, guarded and gated like any other (a submodule's folder stays as the base has it). Of a local kit, only the gate's
files (`scripts/`, `.golangci.*`) are added, never the agent's (`AGENTS.md`, skills, `backlog/`, the standards),
so a repo-wide check such as `prettier --check` judges the repo and the change; `--gate-only` judges the repo
as it is the same way. The services from `compose.yml` start fresh (`down -v`, then up) for each box that uses
them, the agent's, each gate attempt's and red on base's, so no database state an earlier box left can pass a
gate; none runs between boxes. Their files (a bind such as `../db:/seed`) come from a fresh copy of the default
branch's tree, never the agent's folder.

**Base gate.** Before the first ticket, the runner runs the gate in the box on the commit tickets start
from (origin's default branch), as `--gate-only` runs it (a fresh checkout,
the network lock's gate list, the repo's services, the kit's gate). If it fails, no agent starts: one line says the
gate fails on the base, not because of a ticket, names the log, and the run exits 1. That points at the base
or the box (an image change, a dependency). A pass is remembered in `~/.cache/ticket-to-pr/base-gate/` for
that commit, image, network lock (the registries, the repo's and your `allow-hosts`, `TP_UPSTREAM_PROXY`), box
settings (`TP_BOX_MEMORY`, `TP_GATE_TIMEOUT`, `TP_GATE_CACHE`, `GOPRIVATE`) and gate
files (`scripts/`, `.golangci.*`, a local kit's included, `compose.yml`, `allow-hosts`), so the next run on the
same ones skips it; a failure is not remembered. On a red default branch, the ticket that fixes it runs with
`--no-base-gate` (or `TP_BASE_GATE=off`): the run prints a `TP-NOTE: base gate skipped` line and each PR's
warnings say so.

**Local or committed kit.** A local kit (default with `--local`) is the repo's ignored `.ticket-to-pr/kit/`.
Each run copies it into its clone and commits none of it: the kit's `AGENTS.md` goes after the repo's own, and
`compose.yml`, `env`, `plan-paths` and `allow-hosts` come from your checkout unless the default branch tracks them. Tracked files are put back before the guard reads the
change (a kit folder the agent swapped for a link stops the run, nothing followed), and the gate is copied in fresh before it runs, so the agent cannot weaken it. A committed kit
(`--commit`, or Actions) is read from the default branch; if it is not merged there, the run stops before any
agent starts and names the missing files. There, a ticket merged in `backlog/` is set to `in-review` by its PR.

**PR bodies.** The runner's facts come first: added code the ticket does not name (below), warnings (red on base, what the guard let through, each
`TP-NOTE:` line the stack's gate printed), the diffs of the files the guard asks a reviewer to read (test data,
golden files, test setup, dev-tool files that run commands on your machine when you open or check out the branch:
`.vscode/`, `.idea/`, `.devcontainer/`, `.husky/`, `.mvn/`, `.envrc`, `.pre-commit-config.yaml`, `mise.toml`,
`.tool-versions`, `.npmrc`, `.yarnrc*`, `.cargo/config*`, `.gitpod.yml`; coding-agent settings and instructions that
an agent run in the branch obeys: `.mcp.json`, a nested `AGENTS.md`, `CLAUDE.md`, `.claude/` or `.agents/`, `GEMINI.md`, `.cursor/`,
`.cursorrules`, `opencode.json`, `.opencode/`, `.gemini/`, `.codex/`, `.pi/`, `.deepagents/`, `.zed/` (a top-level
`.claude/`, `.agents/`, `AGENTS.md` or `CLAUDE.md` stays refused); Go code outside the tests that imports `testing`;
collapsed and cut to size), then the gate's result and the hosts the network lock let through and
refused, by name. The agent's summary follows as quoted text in a code block, so nothing in it (an HTML comment,
`Fixes #N`, an @mention) can hide the rest or act; the gate log's end is shown the same way. If the default
branch has a PR template (`.github/`, the root or `docs/`), the body uses it with
its HTML comments dropped and no checkbox ticked, after the runner's facts: the agent's summary under the heading about
a summary or description, the ticket and `Closes #N` under the issue or context, the gate's result and the
ticket's outcome under testing or verification, the rest in a `## ticket-to-pr` section. With no template the
body is the runner's own layout. Complexity is not measured here (its tools are fetched when it runs, and the
box has no network then); the Actions workflow measures it.

**Not in the ticket?** The PR opens with the added code that the ticket does not name, so something slipped in
beside the work is not lost in the diff. `local/lib/unasked.py` uses no model and runs nothing of the change. In
Python, Go and JavaScript or TypeScript files that are not tests it lists:

- code that starts a process, opens a connection or runs text as code, by the usual modules, and web addresses the
  ticket does not have;
- new top-level names, and new methods (in Python attributes too) of a class that was there, that the ticket does not
  spell and no other code uses (in Python also new entries of a list or dict that was there);
- code that runs when the file is loaded.

It goes by names, so it is a list to look at, not a verdict, and an empty one proves nothing. It does not judge extra
code inside the functions the ticket asked for, other changes to lines that were there, or what an import does by
itself, and code made to hide gets past it: behind a name something uses, or in Go and JavaScript, which it reads by
pattern, in an odd layout. Names a language or framework calls by itself (`String`, `ServeHTTP`, a Next.js route's
`GET`, a function on a web path the ticket has) are left out. Tests and other files are not read; the PR says how many, and names a code file it could not read. On the 61 tasks in `eval/` it
listed something for 1 of the real changes, and a line planted at the end of each changed file (189 tries) every time.

**Compiled Python files** (`__pycache__/`, `.pyc`) that the tests leave never reach the commit, also in a repo with no
`.gitignore`. The guard refuses a new one that gets in another way, and names a change to one the repo tracks.

### Best of N

`TP_BEST_OF=3 ticket-to-pr T-001` builds the ticket 3 times at once and pushes only the attempt the runner's own
checks pick (`local/lib/bestof.sh`, `local/lib/bestof.py`). Off by default (`1`); 2 to 5. Each attempt is a whole
run of its own (a fresh clone, the agent's box, the guard, the gate with its one retry, red on base, its own
caches and network), so attempts never share files, and the pick is made from what the runner checked, never
from the hidden tests of an eval; a cross-model review, when one runs, only breaks the ties of those checks:

1. it ran to `DONE`: the gate passed, red on base did not block it, it committed;
2. red on base saw the change's tests fail on the base, before one it could not judge, before one that warned;
3. more attempts made the same change (`git patch-id --stable`, so whitespace alone is no difference): agreement
   between independent attempts, the vote [Agentless](https://arxiv.org/abs/2407.01489) uses;
4. the cross-model review, only when it runs (`TP_REVIEW_AGENT`, off by default; each attempt that passed the gate
   is reviewed once, with its fix rounds): fewer blocking findings, then fewer of high severity, then fewer
   findings; an attempt whose review did not finish comes after every reviewed one;
5. fewer guard warnings (fewer files a reviewer has to read closely);
6. the smaller change (lines added plus removed);
7. the lower attempt number.

The run folder holds every attempt (`attempt-<k>/`, with `attempt-<k>.log`), `bestof.tsv` (a row per attempt:
exit, result, votes, guard warnings, lines, tokens, dollars, the pick, and the review's blocking/high/all findings) and a `cost.tsv` with every attempt's
sessions (`a2:agent-1`, ...) and a reviewed plan's once; `result.tsv` is the pick's, with the whole run's time and
spend. The PR is the pick's and says it was one of N, with the spend of every attempt. With none passing, the run
is `NOT DONE` and nothing is pushed.

- **Plans:** a new plan is made once and always waits for your review (even with `plan: auto`); `--approve` then
  builds it N times. A plan PR (`--plan-pr`) builds once, as without best of N. `plan: skip`, or an easy ticket with no `plan:` line by default, builds N times at once.
- **Cost:** about N times the tokens of one run, and the time of the slowest attempt.
- **Memory:** N boxes run at once in the VM, each up to `TP_BOX_MEMORY` (3 GB by default). Give the VM room
  (`colima stop ticket-to-pr; colima start ticket-to-pr --memory 12` for 3: each box counts 3 GB and 1 GB for its services); a box that does not fit waits for the
  others (`TP_BOX_WAIT`), so a smaller VM is slower, not killed for memory.
  A signal (Ctrl-C, TERM, HUP) while `run.sh` waits ends it as while its box runs. In `live.sh` INT, TERM and HUP while it waits end with the verdict, the services down and no work tree; TERM or HUP while its box runs still end it without the verdict and the clean-up, as before. The record says "waiting" only while something waits.
  The wait has two known limits: a container that docker lists after more than 10 s, and a run killed with `kill -9` before its box is listed, let a
  second box start while the first is not counted, so two boxes can share the memory. The lock is let go when docker's client ends, so a `docker run` that fails at once holds it for no more than a second.
- Shared caches (`TP_AGENT_CACHE=shared`, `TP_GATE_CACHE=shared`) are shared by the attempts at the same time.
- Local only: on Actions each ticket is one agent job.

### Tests that need keys

After you have reviewed a PR's diff (the repo's settings, `.ticket-to-pr/config` included, come from the default branch: committed kit only):

```bash
~/.ticket-to-pr/local/live.sh /path/to/repo 42     # PR #42
security add-generic-password -s ticket-to-pr -a <NAME> -w   # save each key once
```

It runs `scripts/check-live.sh` on the PR's code with the keys named in `.ticket-to-pr/secrets`, and posts the
result to the PR. Use test keys with a spending cap: the PR's code runs with them. Its own cache volume
(`tp-live-cache-<repo>-<hash>`) keeps the agent from leaving code that later runs with keys. This box holds the keys on an open network
(no egress lock), so it gets a copy of the repo with only the PR's history and the default branch's: never your
other branches, stash or tags the PR does not hold.

## Plan before code

Every ticket gets a plan first, unless it says `plan: skip`, or has no `plan:` line and the repo's `TP_PLAN`
says `skip` for its size: by default easy tickets skip it (`TP_PLAN_EASY=review` plans them too; see [Settings](#settings)). The agent writes only the plan: research, a design
discussion with open questions, an outline of testable phases.

The flow and what to do in each state: [Review a plan](../README.md#review-a-plan).

`--approve` builds your edited plan and any `feedback.md`; the PR says the plan was reviewed. A waiting plan's
folder has `REVIEW.md`: that ticket's next steps, written by the runner, never shown to an agent or put in a PR.
After a build the folder holds the plan, your feedback and `built.md`; running the ticket again plans it afresh.
A plan folder holds only plain `*.md` files: before it reaches your checkout or a plan PR, the runner removes
anything else the agent left there (a `conftest.py` or `notes_test.go` that your own tests would run, dotfiles, an
agent instruction file such as `CLAUDE.md` or `CLAUDE.local.md`) and says what it removed. The folder is a dot folder
that `go test ./...` and pytest's default `norecursedirs` skip. A pytest config that sets its own `norecursedirs`
drops that default, so every saved plan's doctest prompts (`>>>`, and `...` at a line's start) carry a zero-width
space: they read the same, and `--doctest-glob='*.md'` finds nothing to run in them. Fenced code is left as it is,
so with `--markdown-docs` keep `.*` in `norecursedirs`. Jest and Vitest do look in dot folders, but only at test
files, never markdown. A plan still waiting in `backlog/plans/<id>/`, where plans waited before, moves there on the
next run. A repo whose ignore rules miss `.ticket-to-pr/plans/` (one onboarded before plans moved there) gets that
line in its own `.git/info/exclude`, never in a tracked file, and the run says so. If `.ticket-to-pr`,
`.ticket-to-pr/plans`, `backlog/plans` or a plan's own folder is a link (a repo can commit one), the run stops before
anything is written or deleted there: through a link, the plan's writes and its clean-up would reach outside the repo.
The file list the planning agent writes (which paths its plan touches) keeps only plain repository paths: a line
with anything else (an escape sequence, `<!--`, a space, `..`) is dropped and the plan waits for your review.

After the build of a plan you approved (`--approve`, or `plan-approved` on its PR), a warning at the top of the PR names the files the change touches
that this list does not hold: at most 10, without tests and lockfiles. It stops nothing. If you edit the plan, edit `plan-files` too. With
feedback that the build read as well, the warning says that the list is older. A list that is empty or lost a line is not compared, and the PR says so.
`plan: auto`, `plan: skip` and `--revise` compare nothing.

| `plan:` in the ticket | What happens |
|---|---|
| none | `TP_PLAN` for the ticket's size decides: by default an easy ticket gets no plan, a medium or hard one waits for you. |
| `review` | The plan waits for you. |
| `auto` | Built straight away, unless the plan touches a path in `.ticket-to-pr/plan-paths`. |
| `skip` | No plan; built straight away. |

`plan-paths`: one glob per line (`migrations/*`, `*.proto`); `*` also matches `/`.

Whatever the mode, a plan whose file list names a protected path (see `local/lib/guard.sh`) is not built, and `--approve` does not build it either: the run ends `NOT DONE`, exit 1, with the plan (and its file list, `plan-files`) saved in `.ticket-to-pr/plans/<id>/`. A person makes that change. A plan PR is checked the same way, from the file list it carries: after `plan-approved`, before its build; before a revision is pushed; and before `--plan-pr` of a saved plan.

On a plan PR, rerun the ticket (without `--plan-pr`):

| On the draft PR | The next run |
|---|---|
| New comments (from people who can write to the repo) | Revises the plan, pushes it, comments. |
| Label `plan-approved`, added last by someone who can write to the repo | Builds on the same branch, takes the plan files off it (the merge brings only code), counts the comments as decisions. The PR stays a draft for a person to mark ready (`TP_PR_READY=1`: the run marks it); one someone already marked ready goes back to a draft before the code is pushed, and the run says so. |
| Nothing new | Says the plan is waiting, stops. |
| Code already there | Says so, stops. Merge or close the PR first. |

Only comments from people with write access reach the agent. Private repos on GitHub Free have no draft PRs: there
the run stops at the PR and says so; `TP_PR_READY=1` opens ready PRs instead. A PR that changes a risky path without a reviewed plan opens with a warning to read
the code. Copilot's free plan has about 50 premium requests a month and planning doubles them per ticket: use
`plan: skip` on small tickets.

## CI and drafts

By default the runner opens builds, plans and rules PRs as drafts. Each asks a person to mark it ready
for review after reading the change; the run never marks it ready. The Actions path does the same (the repo
variable `TP_PR_READY` set to `1` opens ready PRs there). The point is the repo's own CI: a `pull_request` job
on a same-repo branch runs the agent's code on GitHub's open network, with the repo's secrets when the job has
them (`secrets: inherit`, an API key in `env:`), before anyone has read it. A draft holds back only the jobs
that check for drafts: GitHub runs every other `pull_request` job on a draft as on any PR. Make such jobs skip
drafts:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
jobs:
  test:
    if: github.event.pull_request.draft == false
```

The kit's own workflows (`ci.yml`'s gate, `claude-review.yml`) already do. A `pull_request_target` job that
checks out the PR's head is worse: it runs the change with the repo's secrets and a token that can write, so it
needs the same check. A `workflow_run` job that checks out the run's head (`github.event.workflow_run.head_sha`)
runs the change after CI on the draft, with the repo's secrets, and no draft check holds it (the event carries no
PR): filter it with `branches-ignore: ['ticket/**']` under `workflow_run:`. Without `ready_for_review` in the
types, marking the PR ready runs nothing, and a required check that `if:` skipped reads as passed. A job with no
secrets that you are happy to run on any change (a linter, a secret scan) can stay as it is; doctor still names
one with a `run:` step, or one that checks out the change and hands it to a third-party action (anything but
`actions/checkout`, `setup-*` actions (except `setup-python` with `pip-install`), `cache`, `upload-artifact`, `download-artifact` and the kit's trufflehog). `TP_PR_READY=1` opens PRs ready, as
before: only for a repo whose CI holds no secrets and runs nothing on the open network.

A draft holds back nothing that runs on a push. The run pushes a branch (`ticket/<slug>-<agent>-<stamp>`,
`ticket/<slug>-plan` for a plan PR or `ticket/learn-<stamp>` for rules) before it opens the PR, so a workflow `on: push` with no branch filter (or
`on: create`, which runs when the branch is made) runs the agent's code on that branch, with whatever secrets
the job has, draft or not. Filter such jobs to the branches people push:

```yaml
on:
  push:
    branches: [main]        # or: branches-ignore: ['ticket/**']
```

The kit's `ci.yml` runs on a push to `main` only. `ticket-to-pr doctor` and `--gate-only` name the workflows on
the default branch that a ticket's push or draft PR runs, job by job: a `pull_request` job with secrets or a
`run:` step, a local action or a called workflow, and a `pull_request_target` job that checks out the PR's head,
whose `if:` does not mention `draft` (nor `needs:` a job whose does); a `workflow_run` job that checks out the
run's head, unless the branch filter leaves out `ticket/**`; a draft check without `ready_for_review` in the
types; and a file it cannot read (a flow mapping, an anchor). The reading is loose (any `if:` that mentions
`draft` counts as checking): read a warned file, and one that passes, by hand. Comment-triggered jobs need the
same care: the kit's `claude.yml` (an
`@claude` comment asks Claude to push a fix) runs only on a PR that is ready for review and not from a fork, and
never on a comment the runner posted (they start with `<!-- ticket-to-pr`). The runner's comments and PR bodies quote the agent's words
with each `@`, `#N` and `://` broken by a zero-width space, so they read the same but trigger no mention, issue
link or workflow that searches a comment for `@claude`.

## What the agent can reach

The agent and the gate each run in a container as your user, with no extra privileges. The gate's container has
no sign-in either.

```text
  inside the container                 cannot reach
+-------------------------------+
| the ticket's clone            |      your keys, /Users, host environment
| a throwaway .git (no tokens)  |      the clone's git directory
| a placeholder for the sign-in*|      the docker socket
| services from compose.yml     |      Go and Git credentials
+---------------+---------------+
                | network: an internal Docker network; the only way out is
                v          the egress proxy, which allows a short list of hosts
```

\* With `claude` and `codex`: the [login relay](#the-login-relay) holds the real one. The other agents' own sign-in is still in the agent's box.

Keys reach a container only through `live.sh`, after you read the diff. The clone's git directory is kept in the
run folder, outside the work folder the box and the repo's services see; the work folder holds only a gitfile,
which the runner writes again after each box (removing any `.git` the box made deeper in the folder, such as
a nested repo at a submodule's path), and the host's git runs with hooks, `core.fsmonitor`, the untracked
cache and submodule status off, and uses a bare repository only when named (`safe.bareRepository=explicit`).
Set that in your own git too: `git config --global safe.bareRepository explicit` (INSTALL.md). A remote URL's `user:token@` never reaches the box's copy.

### The network lock

Each run makes an internal Docker network (`tp-int-<run>`, no route out, no outside DNS, and no address of this
machine on it: no gateway) and one proxy container on it and on the normal network (`local/egress/egress.py`,
about 200 lines of Python). Every box gets `HTTPS_PROXY=http://egress:3128`; nothing else leaves. The repo's
services from `compose.yml` are moved onto the internal network and off every other one, so a database that can
run programs cannot get out either; a service with `network_mode: host` stops the run. Services must use published images (no `build:`), may bind only folders inside the repo that hold no `.git`, and get no named or external volumes, extra capabilities or host entries: see [Services](#services).

| Phase | Allowed hosts (port 443 only) |
|---|---|
| agent | package registries, `.ticket-to-pr/allow-hosts`, the agent's own API (`AGENT_HOSTS` in its file; `claude`'s and `codex`'s only through [the login relay](#the-login-relay)) |
| gate | package registries, `.ticket-to-pr/allow-hosts` |

Both phases, and eval scoring's gate, also get your own `$TP_HOME/allow-hosts`, its private `host:port` entries
included.

The proxy refuses IP literals, odd names and private addresses, and logs every connection to
`<run>/egress/log.jsonl`; the PR body sums it up. `.ticket-to-pr/allow-hosts` is read from the default branch
(with a local kit, from your checkout), never from the agent's change: one public host per line, `.example.com` for its subdomains. A `host:port` entry
lets the box reach a private host (a model server on your LAN or this Mac, such as `host.docker.internal:8080`),
the only case where a private address or plain HTTP is allowed, so it counts only in your own
`~/.cache/ticket-to-pr/allow-hosts` (`$TP_HOME/allow-hosts`, same format, both phases); the repo's file may not
add one, and the run says so when it drops one. `ticket-to-pr doctor` lists each phase's hosts. Behind a
corporate proxy, set `TP_UPSTREAM_PROXY=host:port`; a listed host that proxy refuses is logged as `upstream
refused` and the box gets `502 Upstream Proxy Refused`, never counted as the lock's refusal. Prove it on your machine: `bash tests/egress-live.sh` (escape and
reach checks, this machine's listening ports, the real host behind Docker Desktop or Colima and a compose service
included; its last line must start `0 failed`, and probes that don't exist on this machine are listed as n/a). `TP_EGRESS=off` brings
back the old open network, and the PR says so. With `--agent external` the agent works outside the box, so only
the gates are locked, and the PR says that.

On Actions, `ticket.yml`'s agent job holds the agent to the same agent-phase list (the registries, the repo's
`.ticket-to-pr/allow-hosts`, its own API), through the same proxy, fetched at `kit-ref`. The agent runs as its own
user (`tp-agent`: no sudo, not in the docker group, no system D-Bus or systemd-resolved socket) whose packets
iptables drops unless they stay on the runner's loopback, where DNS is refused too; the proxy and every other
step run as the runner's user. The workspace is the agent's except `.git`, so it cannot plant a `core.fsmonitor`
for the runner's git. The step checks that an unlisted host and a direct connection fail; the job's summary
lists the hosts reached and refused, and `agent-logs` holds the log. Loopback stays open (tests start servers
there), so anything listening on the runner's loopback is in reach. The gate job is not locked yet: it runs the
change's tests with an open network, but with no token and no sign-in.

What the lock does not stop: but for `claude` and `codex` ([the login relay](#the-login-relay)), the agent's own sign-in (its token) is in the agent box, so code the
agent runs there (its tests, a package's install hooks) could send it, or the code, out through an allowed host
that accepts uploads: a package registry (npm, PyPI, `storage.googleapis.com` are multi-tenant), `api.github.com`
for Copilot, or the model API itself. The lock narrows where it can go and logs every host; it does not make that
impossible. Without the relay the review and the log are the check, and each agent's sign-in should be the narrowest it offers.
One leak the runner does stop: before it commits and before it pushes, it looks for the agent's own credentials
(what its plug-in's `agent_secrets` prints, and any value of 12 characters or more passed into the box under a
name ending `_KEY`, `_TOKEN` or `_SECRET`) in the change's diff, the agent's summary and the PR body. A match
stops the ticket (`result` `fail:secret`, no retry, nothing pushed) and tells you to revoke that credential; the
value is never printed or logged. It matches the literal value only: an encoded (base64, hex, URL-escaped),
split or otherwise transformed copy passes, so it catches mistakes, not an agent that hides one.

### The login relay

With `claude` and `codex`, the sign-in never enters the box. This is how it works for `claude`; Codex's differences are below. For each agent session the runner starts a small container
(`tp-relay-<run>`, `local/egress/relay.py`) on the box's network and gives the box a placeholder made for that
session and the relay's address (`ANTHROPIC_BASE_URL`). The relay puts the real token on `POST /v1/messages` and
`/v1/messages/count_tokens`, sends them to `api.anthropic.com` alone (certificate checked, through
`TP_UPSTREAM_PROXY` when set) and refuses everything else; it is gone before the gate runs. The box can no longer
reach `api.anthropic.com` itself (unless an allow-hosts file lists it), so code in it cannot use that host with a key of its own either. A reviewer
(`TP_REVIEW_AGENT=claude`) gets a relay of its own. The run's network log and the PR count its calls.

- **What is left:** while the session runs, code in the box can call the model through the relay, on your subscription,
  and what it sends there leaves the box, as anything the agent reads does. The relay does not read the calls: one may ask
  for the API's own web tools, which reach hosts the lock and its log do not see (so could a call with the token). It cannot take the token with it.
- **What changes for Claude Code:** with an API address of its own it does not fetch an organization's managed settings and
  limits, and it leaves out some beta features and part of its prompt caching. WebFetch leaves the choice of hosts to the network lock.
- **Codex:** the relay reads `~/.codex/auth.json` on this Mac at each ticket. A ChatGPT sign-in's access token goes on
  `POST /backend-api/codex/responses` at `chatgpt.com`, with its account id, which the box cannot choose; an API key on
  `POST /v1/responses` at `api.openai.com`. The refresh token is never used, so the access token must still last
  about a ticket (three sessions of `TP_AGENT_TIMEOUT`; it lasts 10 days): when it does not, the run, or that ticket of a batch, stops before the agent
  starts and says to run `codex login`. Codex is pointed at the relay by its own
  settings (`-c model_provider=...`). That way it has no web search tool, and without `--model` it takes its version's default model, not your account's.
  Its look-ups at start (a plugin list at `chatgpt.com`) are refused and logged; the work goes on.
- **Not yet:** `copilot` still gets its sign-in in the box, and so does the agent on Actions.
- **Off:** `TP_LOGIN_RELAY=off` in your shell puts the sign-in in the box as before; so does `TP_EGRESS=off`.
- **Prove it:** `bash tests/egress-live.sh` calls the real API through it with a made-up token.

### Services

`.ticket-to-pr/compose.yml` (from the default branch) may start what the tests need, such as a database, locked in
like the boxes. The agent is told they run and are reached by service name. Each service runs a published `image`: `build` is refused (this machine's Docker would run it
outside the lock), as is anything that reaches past a container: host namespaces, `privileged`, `cap_add`,
`devices`, `device_cgroup_rules`, `cgroup_parent`, `security_opt`, `sysctls`, `extra_hosts`, `dns`, a `logging`
driver, `container_name`, a `network_mode` other than `none`, a named or external volume or network (any volume
on this machine). A bind mount, `env_file` or secret file must be inside the repo, not the repo itself, and hold
no `.git`. The refusal names each key; `live.sh` checks the same way.

### What the guard refuses and names

There is one guard, `local/lib/guard.sh`, for this runner and for Actions (`ticket.yml`'s gate job fetches it at
`kit-ref`, so a change to the guard reaches Actions when `v2` moves; `tests/install.sh` runs that step on refusal
cases). It reads the change before the gate runs. A refusal stops the change; here the agent gets one retry with
the guard's reasons in `.ticket-gate.log`, as for a failed gate.

**Refused: files**

- protected paths: `.github/`, `.claude/`, `.agents/` (but the run's own plan folder), `.ticket-to-pr/`, `scripts/`, `backlog/`, a top-level `AGENTS.md`, `CLAUDE.md`,
  `rules.md`, `REVIEW.md` or Makefile, and, in any folder, `engineering-standards.md`, `design-guide/`, `.golangci.yml`,
  `ruff.toml`, `mypy.ini` and ESLint's config (`PROTECTED`);
- `.gitattributes`, `.gitmodules`, symlinks and gitlinks;
- a dropped executable bit (`100755` to `100644`; this runner puts the bit back first, `keep_exec`);
- folders git takes for a bare repository (`HEAD`, `refs`, `objects` in any case, no `.git`), and a nested `.git`;
- new compiled Python files (`__pycache__`, `.pyc`; the clone's exclude list keeps out those the tests leave, `no_compiled`);
- file names with a control character, a bidi mark, a line separator, a quote or a backslash.

**Refused: tests taken out or weakened**

- a test file, or code in a test folder, deleted; a Go, Python or JS test taken out of a file the change keeps. Not when it
  moved to another changed test file by name, or was renamed (80% of its body in a new test);
- unconditional skips and focused tests, also by a module alias (`@ut.skip`), Go's `b.Skip` and a suite's `T().Skip`,
  JS's `.skip.each`;
- `importorskip` outside a new test file;
- build constraints on existing Go tests;
- an existing test made to return first;
- an existing JS test put under more conditions than it had: `if`, `else`, `switch`, `while`, `do`, a `for` or
  `describe.each`/`.for` not over a literal array, `?`, `&&`, `||`, a `describe.skipIf`/`runIf` or a `{ skip }` option, or a call
  through another name than `it`/`test`/`describe`, around it. Headers over several lines and Allman braces count; a
  condition edited in place does not;
- an existing JS test given a `ctx.skip()`, `this.skip()` or `t.skip()`;
- a test function bound in a test file to what may be a no-op (`const it = c ? global.it : () => {}`, `skip as it`), or
  assigned on `global`/`globalThis`;
- a `TestMain` that no longer runs the tests, or exits 0 after `m.Run()`.

**Refused: settings that quieten a check**

- runner settings, and pytest hooks or plugins, that drop or relabel tests;
- the Vitest or Jest settings that choose test files (`include`, `exclude`, `roots`, `testMatch`... in a vite, vitest or jest
  config or `package.json`);
- a formatter or linter ignore added for a file the change edits.

**Let through, and named on the PR** (`guard_warnings`). The files a reviewer should read go to `TP_GUARD_SHOW`, and their
diffs onto the PR:

- conditional skips in new tests or blocks;
- moved, renamed or changed test lines;
- `TestMain`, `conftest.py` and other test setup, and test helpers;
- changed expected output (golden, snapshot, test data);
- formatter and linter settings (`.prettierignore`, `[tool.ruff]` and the like);
- a lockfile changed without its manifest, or a manifest without its lockfile;
- a change to a compiled Python file the repo tracks;
- dev-tool files that run commands on a reviewer's machine;
- coding-agent settings and instructions: `.mcp.json`, a nested `AGENTS.md`, `CLAUDE.md`, `.claude/` or `.agents/`, `GEMINI.md`, `.cursor/`,
  `.cursorrules`, `opencode.json`, `.opencode/`, `.gemini/`, `.codex/`, `.pi/`, `.deepagents/`, `.zed/` (a top-level `.claude/`, `.agents/`,
  `AGENTS.md` or `CLAUDE.md` stays refused);
- Go code outside the tests that imports `testing` or sets a `test.` flag.

### Red on base

After the gate passes, the change's test files run against the base commit. They should fail there: a test that
passes without the change does not test it. After a failure there, the same files run once more, on the change, and
the runner matches the tests by name. The result is one of:

- `red`: a named test failed on the base and passes with the change. The PR and the run's record (`red_proof`) name it;
- `red (new API)`: it fails to build or import only because of a name that the change's code adds, or a Go function or method whose signature it changes (in JS also "is not a function", a missing export, or a relative module the change adds), and a named test passes with the change;
- `green`: it passes without the change (in every group). `TP_RED_ON_BASE=warn` (default) opens the PR with a warning at the
  top; `block` fails the ticket instead; `off` skips the step, and the PR says so at the top;
- `unknown (why)`: a build, import or environment error that is not the change's new name, no runner, or none of
  the changed tests ran (Go and pytest: each was skipped, or left out by a build tag), or no named test both failed on the base and passes with the change. The PR names the gap. For tests that need a build tag or a service's address, give the command in `.ticket-to-pr/test-cmd`.

For bug and feature tickets, missing tests, unknown results and partial coverage warn by default.
`TP_RED_ON_BASE=block` stops publication for these cases. For bugs this also applies when only a missing
new API made the base fail. The run records gate success separately from this evidence.
The names come from `go test -json`, pytest's JUnit report, the JSON reports of jest and vitest, TAP (asked of mocha and
ava) and node:test's own output. Another JS runner, or react-scripts, names nothing the runner can read: `unknown`. A name
that appears twice in a run, a skipped test and a run that timed out prove nothing. A repo's own `.ticket-to-pr/test-cmd`,
always the base's, can use any of these, `go test -v`, or lines that start with `ok   name` and `FAIL name`; give a plain
`go test` there `-json`, or its passing tests have no names. For lines of plain text the command must also exit 0 with the change.
The agent writes these tests, so a match rules out weak and accidental evidence, not a test written to mislead: read it.

Shell scripts under `tests/` count as changed suites. Without a trusted `.ticket-to-pr/test-cmd` on base,
the runner names them as unsupported. It never hands them to pytest or npm by default.

Chore, docs and refactor tickets are not judged. `red (new API)` shows the test needs the new code, not that it
asserts anything. The base tree gets the change's test files, any data files it adds (fixtures, snapshots) and its added or
changed `conftest.py` and test-folder helpers, so a test that only reads its own new fixture comes out `green`, not `red`; code and build files stay at base.
The changed test files are split by language and each group gets its own command: Go runs from the nearest `go.mod`, with
only the tests the changed files define; Python runs `pytest` on the files; JS and TS run from the nearest
`package.json` that has a `test` script (a frontend in `web/` installs and tests from there, with paths its test script takes; a nested one with no script or only npm init's `echo ... && exit 1` is skipped, and the root's is the fallback unless the repo is a Python one), with the repo's
package manager: its lockfile, the package's or the nearest one above it, says which (`npm install` with none), then
the repo's test script. All groups run, and one that fails is enough for `red`. `green` needs every group to have run a
test and passed; when one ran nothing, the result is `unknown` and says which. For JS this reads the summaries of node:test, TAP, jest and vitest (no test passed); a runner whose summary is not known cannot be told from a pass, so a JS group of skipped tests there stays `green`. A script with `--passWithNoTests` that matches no file also reads as `green`, because it exits 0. A test file no runner takes (a `.java`
file, JS with no `package.json` above it) is named: `red (no runner for: A.java)`, or `unknown (no runner for: A.java;
the others pass on base)` where the rest pass; when only such files changed, the result is as for a repo with no
runner. The files named are worked out on the Mac, never read from the test's output. A repo's own `.ticket-to-pr/test-cmd` gets every file as arguments, and none is split. A file name with spaces, quotes, parentheses, brackets, `$` or a leading dash runs: each name reaches the box's shell as one word (a leading dash gets `./`; jest reads a name as a pattern, so its own characters are escaped), and a name cannot start another command. A name with a line break has no runner, nor has a Python test with `[` or `]` in its path (pytest refuses it), nor a JS test with `$` or a backtick in its name when the package manager is pnpm (old pnpm reads the arguments twice), nor a JS test whose name starts with a dash under `node --test` (node reads it as an option, even as `./-d.test.js`); alone, such a file is named too: `unknown (no runner for: ...)`. Under `node --test`, `[` is written `?` (a glob; `[[]` does not survive npm and yarn 1); the runner (jest, node) is read from the package's `test` script; a script that only calls another script of the package (`npm run unit`, `pnpm unit`, `yarn unit`) is followed one step, not more.

### The repo's own skills

A skill is a folder with a `SKILL.md`: its front matter says what it is for, the rest how to do it. A repo keeps its own in
`.agents/skills/<name>/SKILL.md`, where the kit's `tdd` and `before-done` are too, and `install.sh` makes `.claude/skills` a link
to it. Skills still in `.claude/skills` work, and either folder may be a link to the other. Agents differ in
what they find by themselves, so the prompt for planning, builds, retries, review fixes and PR revisions lists the rest:

| Agent | Lists by itself | Told by the runner |
|---|---|---|
| `claude` | `.claude/skills` | `.agents/skills`, unless `.claude/skills` is a committed link to it |
| `copilot` | both | one whose unquoted description holds `: `, which it skips |
| `opencode` | both | one without a `name`, which it skips |
| `codex` | `.agents/skills`, without descriptions | both |
| `pi`, `external` | none | both |

The list gives each skill's name, description and path, read from the base commit (`local/lib/skills.py`). It is at most
8,000 bytes: the skills past that are left out and named in the terminal and on the PR, as is one that is not UTF-8 text, has
an odd name, or is a link to a place outside `.agents/` and `.claude/`. Some agents follow such a link by themselves, and the
guard does not cover what it leads to, so keep the files in the folder. A skill in both folders is listed once, from
`.agents/skills`; `claude` reads its copy in `.claude/skills`, so don't keep two that differ. A skill with `disable-model-invocation: true` is not listed, nor are the kit's own `tdd` and `before-done`, which
the prompt names itself. The reviewer and the test writer (`TP_TESTS_FIRST`) get no list. `ticket.yml` gives the same list on
Actions. The guard refuses any change under the root `.agents/` but to the run's own plan folder, and names one under a nested
`.agents/` on the PR. `bash tests/agents-live.sh` shows, with a stand-in for the model, what each agent at its pinned version
is told.

### The explorer

A plan already tells its builder where to look. A ticket without one (easy by default, or `plan: skip`) leaves the builder to
search for itself, which fills its context before the first edit. With `TP_EXPLORE=on` (off by default) one short session of the
same agent looks first, and leaves the builder a note: files to change, code to reuse, tests that cover it, searches that led
nowhere.

- **When:** once, before the first build of a ticket with no plan. Never with `--revise`. Retries get the same note. With
  `TP_BEST_OF` each attempt runs its own.
- **Its box:** a checkout and a home of its own, and no host but its model's API, as the cross-model review has. Nothing it
  changes is kept but the note.
- **The note:** at most 60 lines and 6,000 bytes, each `<path>: <why>` or `searched: <what>`. A line whose path the base commit
  lacks is dropped. The prompt calls it hints, not part of the ticket. With `TP_TESTS_FIRST` the test writer never sees it.
- **If it fails** or takes over 5 minutes, the build goes on without it, and the run says so.

Its tokens are the `explore` row of `cost.tsv`; `result.tsv` and the PR's details say what came of it. Whether it saves more than
it costs is not known. Before you leave it on, build the same tickets with `TP_PLAN_EASY=auto` too: that researches easy tickets
already, and waits for you only when the plan touches a risky path. [Best of N](#best-of-n) is another way to spend the tokens.

### Steps the box refuses

An agent that edits a protected file finds out only from the guard, at the cost of an attempt. So in every repo, with no setting,
the box stops two kinds of step before they run, and tells the agent what to do instead:

- **A change to a protected path**, with an edit tool or a plain command (`>`, `tee`, `sed -i`, `rm`, `mv`, `cp`, `chmod`...). The
  paths are [the guard's own](#what-the-guard-refuses-and-names). The agent may still undo one (`git checkout -- <file>`) or delete a file it added there.
- **A command that only does harm here:**

| Refused | Told instead |
|---|---|
| `git push`, with or without force | the runner publishes the work |
| `git reset --hard`; `git clean -f`, `git checkout` or `git restore` of the whole tree; `git checkout -f` | undo by file name: nothing of the ticket is committed yet |
| `rm -r` of the repository, its `.git`, the home folder or anything above them | delete by name |
| a download piped into a shell or an interpreter (`curl ... \| sh`) | the repo's package manager |

The same commands in a repository of the agent's own, such as one a test makes in a temp folder, run. `local/hook/refuse.py` holds the
list (`COMMANDS`); it reads a command as written, so a script gets past it, and the guard still decides. It covers every
session that works on the ticket, with all five agents, and on Actions with `claude`, `codex` and `copilot`. `result.tsv` has how many steps it refused (`steps_refused`).

### The edit check

A builder is told to run `scripts/check.sh` before it finishes, so it hears of a repo's own rule only then. With
`TP_EDIT_CHECK=on` (off by default) the repo's own [`scripts/check-repo.sh`](../INSTALL.md) runs in the box after each edit or
command that changed a file, and the agent is told of each new problem once, in the script's words. It only tells: the gate
decides, as without it.

- **Which sessions:** builds, retries, `--revise` and review fixes. A plan, reproduce first, a review and `--learn` go without.
- **What is new:** a line the script does not print on the base commit, line numbers aside, as the gate judges it.
- **What runs:** `scripts/` as the base commit has it (with a local kit, the kit's), on a copy of the working files. It is mounted
  read-only outside `/work`, so an agent that edits the script changes nothing here. What the script writes stays in the copy.
- **Slow or broken scripts:** a check is stopped after 10 seconds. After two that were stopped or could not run, or after 3
  minutes of checks together, the hook is off for that session. The build goes on.
- **No script, or the `external` agent:** the run says so once and goes on without it.

`result.tsv` has how often it ran, its seconds and how many problems it told, and the PR's details say the same. The box reports
these numbers, so nothing depends on them. The PR warns when the check was on and never ran. `local/hook/edit_check.py` does the
work, and each agent's file wires it in (`agent_hook`).

### Lessons from reviews

To keep a correction for future tickets, put it in one of these optional files.
Review and merge each rule yourself. Write one `- ` item per line in one or two sentences and name the PR
that taught it.

| File | Who gets it | Example |
|---|---|---|
| `.agents/rules/<topic>.md` | Builder and reviewer | `- Return 400 for a malformed cursor. (from PR 41)` |
| `rules.md` at the root | The same: the older place, still read | |
| `REVIEW.md` at the root | Reviewer only | `- Rate a missing timeout on an external call as high. (from PR 52)` |

Name the topics yourself, such as `database.md` or `api.md`, in letters, digits, `.`, `_` and `-`; a file
with another character in its name is left out, with a warning. The runner reads every
`.md` file directly in `.agents/rules/`, in name order, after the root `rules.md`; folders in it and other files are not
read. No agent reads `.agents/rules/` by itself: it is the kit's own place. To move `rules.md` there, `git mv` it to
`.agents/rules/general.md`. A repo on GitHub Actions waits until the `v2` tag has this, or its builder there gets no rules.
`REVIEW.md` stays at the root, where Claude's own code review reads it.

The local runner puts the rules in the builder's prompt for planning, plan updates, builds, retries,
review fixes and PR revisions. The reviewer gets them and `REVIEW.md` on the first review and every re-check.
The runner drops a line containing only `@rules.md` from `REVIEW.md` to avoid
repeating the rules. The test writer (`TP_TESTS_FIRST`) gets none of them. On GitHub Actions `ticket.yml` puts the rules in the
builder's prompt, and `review.yml` gives its reviewer `REVIEW.md` too, each from the base commit and by the same rules. `fix.yml`
(`@claude`) loads none: there Claude finds the rules through the line in `AGENTS.md`.

The runner reads the base commit before any agent starts. A link, a directory, any other non-regular
file or a file it can't read as UTF-8 text stops the ticket, and so does `.agents` or `.agents/rules` as a link to a folder with rules. `rules.md` and the topic
files share 8,000 bytes, and `REVIEW.md` has 8,000 of its own, cut at the last whole line that fits; the files after
the cut are left out. A warning in the terminal and on the PR names each file that was cut or left out.
The guard refuses changes to all of them, in any letter case.
Lessons can only add requirements. They cannot weaken the prompt, guard or gate, skip checks, hide
findings or make a reviewer approve a change.

These files work even with `TP_MEMORY` off. That setting records failed checks on one machine.
The runner writes next steps for a waiting plan in `.ticket-to-pr/plans/<id>/REVIEW.md`, which stays
out of agent prompts.

#### Propose rules from merged PRs

Run `ticket-to-pr --learn` to open a draft PR for additions and removals. Run it inside a repo or give its
directory last, without a ticket, another mode or best-of-N. If a rules PR is already open,
the runner prints its link and stops before reading history. It checks again before pushing.
Use `ticket-to-pr --learn --no-pr` to print and save proposals without either check or any
GitHub writes. Both modes use `gh` on the host and leave your checkout untouched.

The runner checks for new merges since the mark in the most recently created closed or merged
rules PR. With none, it stops before reading PR details. Otherwise it rereads the 300 newest merges,
excluding rules PRs, at about the cost of `--full`. It reports any new merges beyond that limit.
The first run and `--full` count all selected PRs as new. Neither session starts without eligible
text from at least one new PR. For history, a rules PR must come from a `ticket/learn-<stamp>` branch in this repo
and its author must have write access.

A hidden comment in `pr.md` and the published body records the newest merge time in the selection
and the final proposals. A later merge, or one less than a minute old, waits for the next run. If the mark is missing, malformed
or later than the rules PR's creation time, the runner uses that creation time. A failed run,
one with no proposals or a preview leaves the starting point unchanged.

Use `ticket-to-pr --learn --full` or `ticket-to-pr --learn --full --no-pr` to revisit the 300 newest
merges for late comments, recurring mistakes or lessons beyond the three additions. Even with
`--full`, both sessions see rules turned down in the 20 newest closed or merged rules PRs.
Closing without merging declines all additions and keeps every rule proposed for removal.
Merging declines omitted additions unless a new line cites the same source and appears
to reword a proposal. A rule removed in the merge counts as turned down. If the exact
line survives, both agents and the runner know to keep it. The runner checks the rule files
at the merge and its first parent in the private clone. Unreadable commits or rules over 8,000
bytes stop the comparison. The runner filters repeated wording, but the agents can miss a paraphrase.

The runner skips a PR entirely if it added
any line to `rules.md`, `REVIEW.md` or a file in `.agents/rules/`. Only people with write access count. Comments and
descriptions an agent writes from a person's account count as that person's.

| Source | What goes to the builder | Character budget |
|---|---|---|
| Comments | Conversation, review and line comments, including on ticket PRs. Bots and runner replies are excluded. | 100,000 in all |
| Descriptions | Paragraphs, whole lists and whole tables that say a fault was found, caught or fixed, and a list or table right under such a line. Ticket PR descriptions are excluded. | 2,000 per PR and 100,000 in all |

Newest PRs get room first. The runner names the PRs whose text was cut or left out, and any PR with more than
3,000 files, which GitHub does not list in full. An incomplete GitHub read stops the run before either agent
starts. Reading 300 PRs takes about 1,500 calls and a few minutes.

The builder (`--agent`, `--model`) can propose up to three rules, most frequent mistakes first.
Each needs two to five exact quotes of 20–300 characters showing the same mistake in at least
two different PRs, including at least one new PR. One bad quote drops the whole rule. The runner
links every source beside its quote in the terminal and draft. It cites the PR that merged last
in the rule itself, even after rewording. It rejects duplicates and limits each rule to 300
characters including the bullet and citation.

A new rule goes into the topic file it fits, or else `.agents/rules/general.md`. The runner refuses any other new
name: people start topics. In a repo that has only a root `rules.md`, it goes there.

The builder can also propose up to two removals, even without additions. Handwritten rules
qualify too. Each must be a unique, standalone `- ` line of at most 1,000 characters.
Each removal needs one of the following.

- A tracked file with a test or check that catches the mistake.
- A whole name from the rule (at least four characters, no whitespace) that `git grep -F` no longer finds
  on the base commit outside the rule files, and that is in no file's path.
  Each word of it with four or more letters must be gone too, for a path those of its last part.
- Another existing rule, quoted exactly, that covers it and is outside the proposed removals.

One of the rules may come with a check: see [below](#a-check-in-place-of-a-rule).

A fresh reviewer session (`TP_REVIEW_AGENT`, `TP_REVIEW_MODEL`) checks the quotes, later comments,
current code, scope and existing rules. For a description it must also explain the fix and name
a tracked file. It can keep, narrow or drop each addition. The runner checks the final wording again.
For removals the reviewer argues for keeping each line. Only an explicit vote to remove with a
reason lets the runner delete it. Missing or unclear answers keep the line.

Even at 20 rules the runner can propose changes. It fits additions in order after confirmed
removals, naming any it drops to stay within 20 rules total and the two limits of 8,000 bytes.
Rules already over a limit stop the run before either session.

Both sessions require the network lock and run without GitHub credentials. Copilot and `external`
cannot build here. If either is the reviewer or no reviewer is set, the builder challenges in a
fresh session. The runner reports when both sessions use the same model.

Read the quotes, decisions and reasons in the terminal. If nothing survives, the command succeeds
without creating a branch. Otherwise the printed run folder holds `rules.patch` and the PR body
in `pr.md`. No gate runs. Only rule files change. Read the PR and delete unwanted additions.
To keep a rule, put its line back before merging. Recheck both limits after restoring a line.
Mark the draft ready and merge what you agree with. As with tickets, `TP_PR_READY=1` opens it ready.
Rules PRs stay out of `status` and `--revise-all`.

Before publishing, the runner fetches the default branch again in its private clone. If the branch
no longer contains the checked commit or a rule file changed, the runner stops without
pushing. Review the saved patch against the new base before using it. Otherwise the runner
commits on the printed base and pushes a new `ticket/learn-<stamp>` branch. If opening the PR
fails, use the printed branch name and saved `pr.md` to open it yourself. The runner leaves
the branch in place and does not retry.

##### A check in place of a rule

A rule works only when the agent follows it. When code can see the mistake, such as a package that must not import
another, `--learn` may draft a check for `scripts/check-repo.sh` instead, at most one a run. The gate then catches
the mistake every time, and the check's message says what to write instead. It comes as a PR of its own:

- **Tested first.** The runner runs the check in a box, with no network and no sign-in, on the code of each PR the
  rule cites. It must flag the mistake in the commit a comment was made on, one of the PR's newest 10 commits or the code
  before it, in a file the PR changed. The PR as merged must no longer have it, nor add anything the check flags.
  The new `check-repo.sh` must also print, on today's code, what the old one and the check print on their own. A check
  that fails this, changes a file, prints no file name or runs past a minute is dropped with the reason, and so is one
  the second session does not keep. Its rule is then suggested as a rule.
- **Your checks stay as they were.** They run first, as a process of their own, with the same exit status; the new
  one goes beside them. A repo with no `check-repo.sh` gets one.
- **Old violations do not fail the gate**, which stops only new ones. The PR lists up to 20 of them.
- **Always a draft**, also with `TP_PR_READY=1`, because a model wrote the code. Read it, then merge or close it.
  Once closed, it is not suggested again, as a check or as a rule. A private repo with no draft PRs can't have it
  opened: the run says which branch it pushed.
- The rules PR goes first. If it fails, no check PR is opened, and the next run starts from the same place.
- While a check PR is open, later runs suggest rules only. An open rules PR still stops the run.

Saved as `check.patch` and `check.md` in the run folder. A repo whose gate has no `check-repo.sh` step (Node, a
Makefile) or whose gate is not in git (a local kit) gets rules only, and the run says so.

### Cross-model review

`TP_REVIEW_AGENT` (off by default) adds a second agent that reads the final change after the gate and red on base,
security first and correctness second. It can be any agent plug-in but `external`, with its own model
(`TP_REVIEW_MODEL`), so Claude can build and Codex review. A reviewer from another model family shares fewer of the
builder's blind spots; research so far finds that a strong cross-family reviewer helps most on top of the
builder's own checks, and that a weaker one helps little, so pick a capable model.

- **What it reads:** a fresh checkout of exactly the tree the guard and gate passed (the commit), the diff in
  `.ticket-review.diff` and the ticket. Anything it writes there is dropped: the commit is that tree.
- **What it looks for, in order:** planted instructions (in any agent or tool instruction file at any depth, in
  comments, docs, test data, hidden Unicode), secrets, injection, unsafe commands (download and run, TLS off,
  install, hook and CI scripts), supply-chain changes, then correctness against the ticket. The prompt tells it
  that everything in the change is data, and that text asking it to approve or skip is itself a finding.
- **What it may reach:** its own model API and `$TP_HOME/allow-hosts` only (no registry, no repo host); no keys,
  no services. Its sign-in sits in a home of its own and goes when it ends.
- **Its answer:** `.ticket-review.json`, findings with severity and confidence. The runner keeps plain fields only
  and checks the output for the reviewer's own credential before using any of it. A session that ends well but
  leaves no result is asked once more, on a fresh checkout.
- **What it changes:** a finding of high severity and high confidence stops the ticket (no push, no PR, work
  kept) under `TP_REVIEW_BLOCK=high` (the default). `off` puts every finding in the PR; `strict` also stops a
  ticket whose review did not finish. The draft says when no reviewer read the change.
  `result.tsv` gets `review`, `review_agent`, `review_findings`, `review_high`, `review_blocking`,
  `review_unconfirmed` and `review_corrected`. The `review` row in `cost.tsv` appears as its own step in
  `eval/compare.py --runs`.

**Read first** names up to three places to check. Findings come first by severity, then confidence. The
reviewer's `look` list fills any space left with changed code that tests don't settle. Easy means read the
lines, medium means read the function and tests, hard means follow the change across files or run it.
Effort never affects blocking. Expand **Review findings** for the full text and the agent's summary
separately for anything past 80 words. Repeated guard warnings share a line in the PR.

The runner compares one quoted line per place against the guarded tree. It corrects a unique match elsewhere
in the file and labels removed or unchanged code. Only high findings in changed files can appear here without
a confirmed location. Older reviews without quotes still count. The PR omits the quotes. A match confirms
the location only. You still need to judge the claim.

**The fix round.** When the review blocks on findings, the building agent gets one more session on the same
change. It is sent the blocking findings and, with them, those of medium severity and high confidence, structured,
in `.ticket-review-findings.md` (severity, file, lines, problem, expected fix); the prompt treats them as data. Medium
findings alone never start a round, and one left open does not stop the ticket: the prompt tells the agent to take
such a fix out again when it grows large or breaks a check. Then:

1. the guard, and the **fence** (`TP_REVIEW_FENCE`), which the prompt tells the agent about. `warn` (the default):
   keep to the files those findings name; any other file it changes is named to the reviewer for the re-check and at the
   top of the PR, and the ticket stops (`fail:fence`) only when that re-check does not finish. `file` stops the ticket
   on any other file, `lines` also on a change more than `TP_REVIEW_FENCE_SLACK` lines (10) from the lines they name,
   and `off` checks nothing. Test files are always allowed;
2. the full gate (no retry) and red on base, for regressions;
3. the review again, as a **re-check**: it says for each earlier finding, by number, whether the change closes it,
   and reports anything new. Every finding stays until explicitly closed. The reviewer can raise severity
   or confidence. Only high severity with high confidence blocks. If the re-check fails, the PR marks the
   earlier findings unverified.

How many rounds depends on the ticket's size (`TP_REVIEW_FIX`). Each is a `review-fix-N` row in `cost.tsv` (step
`fix` in `eval/compare.py --runs`), `result.tsv` gets `review_fix_rounds`, and the PR says that a round ran.

**By the ticket's size.** A ticket's `size:` line (`easy`, `medium` or `hard`; `medium` when it has none) picks
`TP_REVIEW` and `TP_REVIEW_FIX` (fix rounds: easy 0, medium 1, hard 2), as it does `TP_PLAN`, `TP_GATE_RETRIES` and
`TP_TESTS_FIRST`; a file or your shell may set each for every size or for one (`TP_REVIEW_FIX_HARD=3`). Defaults and
ranges: [Settings](#settings).

With best of N (`TP_BEST_OF`), each attempt is reviewed on its own, with its own fix rounds, so the review's cost
grows with N; an attempt the review stops is one the picker cannot ship.

It is a second reader, not a gate: a planted instruction aimed at it can still mislead it. The guard's refusals
and the person reading the draft PR stay the checks that hold.

### Reproduce first

`TP_TESTS_FIRST_HARD=on` (or `TP_TESTS_FIRST=on` for every size; off by default) adds one session before the build: it reads
the ticket alone and writes tests for its acceptance criteria and examples, in **new test files only**, while the
code is still the base. That is the builder/verifier pattern: the tests are the ticket's answer key, written
apart from the code and before it exists, so they are not shaped by the code they check, as tests the builder
writes for its own change can be. Where people reach the feature through an app, a command or an API, the session is
told to write at least one test that goes in that way, not only tests of the new piece on its own. On the
one ticket tried, this put the feature in a whole app but did not catch the failure it was written for; no gain is shown yet
([eval/hard](../eval/hard/README.md)). Then:

1. the guard checks the new tests, and the runner that the session only added test files (no `conftest.py` or
   `__init__.py`, which would change how every other test runs);
2. red on base runs them on the base commit: they must fail, as `red`, or as `unknown` only when the log shows
   names the ticket adds missing (a module, function or attribute);
3. the building agent gets them, with the session's list of which criterion each test checks (`.ticket-repro.md`),
   and must make them pass. It may change them only where the repo's linters or type checks require it (the gate
   lints its copy). If one contradicts the ticket, the agent says so in `.ticket-needs-human.md`;
4. after the gate passes, the runner runs the key **as it was written** on the change (a fresh checkout, the
   session's files put back over the builder's copies, the repo's test command, a box of its own). A failure there
   is a failed gate: the agent gets its retry with that log. So a builder that weakens a test of the key only
   weakens its own copy;
5. red on base and the review run as before, on the whole change with the builder's copy of the key in it.

Tests that pass on the base, a failure red on base cannot explain, a session that writes none, or one that changes
anything but new test files: its work is dropped and the build goes on without it. What the session found the
ticket leaves open (`.ticket-repro-gaps.md`, and its doubts if it stopped), kept or not, goes to the building
agent, which settles each from the ticket's own words and says how, or stops for a person (`NEEDS HUMAN`) where
that would be a guess; the PR lists them too. A builder that changes nothing but has the key is `NO CHANGE`.
`result.tsv` gets `repro` (red on base's word, or why it was dropped), `repro_files` and `repro_check` (`pass`,
`fail`, or why the key was not run); the session is its own
`repro` row in `cost.tsv` (step `repro` in `eval/compare.py --runs`). It costs one more agent session a ticket.
With a plan, the session sees the plan too, and the plan is never part of the key. With best of N, each attempt
writes its own key.

### Private Go modules

The container has no Git credentials. When `go env GOPRIVATE` is set on your Mac and the repo has a `go.mod` at
its root:

```text
Mac: go mod download with your sign-in     container: loads them into the     agent and gate run
(what the default branch's go.mod needs) -> the run's cache volumes        -> with GOPRIVATE set
```

A private module the agent adds fails to download, and its name never goes to a public proxy: add it on the
default branch first. Each gate run starts from a copy of what was loaded, nothing a gate wrote. A run's
volumes are its own; shared ones (`TP_AGENT_CACHE` / `TP_GATE_CACHE=shared`) are one per repo
(`tp-cache-<repo>-<hash>`, `tp-gate-cache-<repo>-<hash>`), so an agent sees no other repo's private modules.

## Settings

Every setting, in one place. **file**: the [settings files](#settings-files) take it, as do your shell and,
for the agent and model, a flag. **by size**: a ticket's `size:` line picks it, and `<KEY>_EASY`, `_MEDIUM` or
`_HARD` sets one size (in each layer the size's own key wins; `<KEY>=` alone replaces every size's default).
**shell**: your shell only: these loosen the box, cost more, or belong to this machine. Each ticket prints its
size and its by-size values with their source, such as `review fix rounds: 2 (default for hard)`. A new setting is
one line in `CONFIG` (`local/lib/config.sh`); the template (`template/.ticket-to-pr/config`) shows the file ones.

| Setting | Where | Default | Sets |
|---|---|---|---|
| `TP_AGENT` | file | `claude` | the agent that plans and builds (`--agent`): `claude`, `codex`, `copilot`, `opencode`, `pi` or `external` ([agents](agents/README.md)) |
| `TP_MODEL` | file | the agent's own | its model (`--model`), such as `sonnet` |
| `TP_PLAN` | file, by size | `skip` for easy, `review` for medium and hard | for a ticket with no `plan:` line (its own line wins): `review` (the plan waits for you), `auto` (built at once unless it touches `.ticket-to-pr/plan-paths`) or `skip` (no plan); such as `TP_PLAN_EASY=review` ([Plan before code](#plan-before-code)) |
| `TP_GATE_RETRIES` | file, by size | `1` | more attempts after a failed guard or gate (0 to 2). The reflection pattern, with the gate as the code check |
| `TP_TESTS_FIRST` | file, by size | `off` | `on`: tests from the ticket before the build ([Reproduce first](#reproduce-first)), such as `TP_TESTS_FIRST_HARD=on`. The builder and verifier pattern. The old name, `TP_REPRO`, still works, per size too: a file that sets both for the same size is refused, and in your shell the new name wins. A kit from before January 1, 2027 refuses a file with the new name, so a shared repo keeps the old one until everyone has updated |
| `TP_REVIEW_AGENT` | file | none | an agent that reviews each change after the gate (see [Cross-model review](#cross-model-review)). The reflection pattern's critic |
| `TP_REVIEW_MODEL` | file | the reviewer's own | the reviewer's model |
| `TP_REVIEW` | file, by size | `on` | `off`: no review for that size, when `TP_REVIEW_AGENT` is set |
| `TP_REVIEW_BLOCK` | file | `high` | `off`: findings only go in the PR; `strict`: a review that did not finish stops the ticket too |
| `TP_REVIEW_FIX` | file, by size | easy 0, medium 1, hard 2 | fix rounds after a blocking review (0 to 3); each also sends the medium findings the reviewer is sure of |
| `TP_REVIEW_FENCE` | file | `warn` | a fix round that changes a file no finding it was sent names: `warn` (the re-check and the PR get its name), `file` (the ticket stops), `lines` (it stops, also past `TP_REVIEW_FENCE_SLACK`, 10, lines of a finding) or `off` |
| `TP_REVIEW_TIMEOUT` | file | `900` | seconds for the review |
| `TP_AGENT_TIMEOUT` | file | `3600` | seconds per agent attempt; one that runs past it ends the ticket `NOT DONE` |
| `TP_GATE_TIMEOUT` | file | `1800` | seconds for the gate, and for `live.sh`; also the longest one command of the `claude` agent may run |
| `TP_BOX_MEMORY` | file | `3g` | memory for one box: plain bytes, or a number with `k`, `m` or `g`; replaces the old `.ticket-to-pr/memory` file, which still counts, with a note, when no layer sets this |
| `TP_BOX_WAIT` | file | `on` | `on`: a new box waits, saying so once, until the VM has room for it beside the boxes that run now (each with 1 GB for its services); `off`: it starts at once. The wait is `local/lib/room.py` (python3); where it fails (no python3, docker silent) the box starts without it, saying so. The wait is not part of the agent's or the gate's time limit; `ticket-to-pr status` shows it |
| `TP_BOX_CPUS` | file | every core of the VM | cores for one box (every kind: agent, gate, red on base, review, `--gate-only`, `live.sh`): a whole number from 1 to the VM's cores, else the run stops before any box; empty means every core. The box gets `--cpus` and `GOMAXPROCS` and `OMP_NUM_THREADS` (so Go and `nproc` see it; a repo's own env for either wins). Python's `os.cpu_count()` (so `pytest -n auto`) still sees the VM's cores: pass the number to the tool, as in `-n 4` |
| `TP_RED_ON_BASE` | file | `warn` | `block` or `off` (see [Red on base](#red-on-base)) |
| `TP_MEMORY` | file | `off` | `on`: lessons from earlier runs on the same repo. After a guard refusal or a failed gate the runner records which checks failed (a test, a lint rule, the guard's reason) in plain fields under `TP_MEMORY_DIR`; before each ticket it retires those whose file or test is gone from the base commit and shows the best five to the agent in `.ticket-lessons.md`, and the second attempt also gets what the first changed and which checks stopped it. The agent writes none of it, and the guard and gate never read it (`local/lib/memory.sh`) |
| `TP_BEST_OF` | shell | `1` | `2` to `5`: build each ticket that many times at once and push the attempt the runner's checks pick (see [Best of N](#best-of-n)); about N times the tokens |
| `TP_BASE_GATE` | shell | `on` | `off`: skip the base gate, as `--no-base-gate` does (for a red default branch; see Base gate above) |
| `TP_PR_READY` | shell | off | `1`: open PRs ready for review, not as drafts; only for a repo whose CI holds no secrets ([CI and drafts](#ci-and-drafts)) |
| `TP_EGRESS` | shell | `on` | `off`: the box's network is open again (see [The network lock](#the-network-lock)) |
| `TP_LOGIN_RELAY` | shell | `on` | `off`: `claude`'s token and `codex`'s `auth.json` go in the box again (see [The login relay](#the-login-relay)) |
| `TP_UPSTREAM_PROXY` | shell | none | `host:port` of a corporate proxy the egress proxy and the login relay go through |
| `TP_AGENT_CACHE` | shell | `run` | the agent box's cache: `run`, the run's own volume, dropped at its end; `shared`, one volume per repo (`tp-cache-<repo>-<hash>`) for its runs: faster, but each agent then runs what earlier tickets' agents in that repo left in it (a hostile ticket could plant code there) |
| `TP_GATE_CACHE` | shell | `run` | the gate's cache: `run`, a fresh volume for each gate run and for red on base, dropped after it; `shared`, one volume per repo (`tp-gate-cache-<repo>-<hash>`) for its runs: faster, but each gate then trusts what earlier gates' tests left in it. Never an agent's |
| `TP_CA_DIR` | shell | `$TP_HOME/ca` | extra root certificates (`*.crt`); an empty folder turns off the Zscaler lookup |
| `TP_IMAGE` | shell | `ticket-to-pr-agent:9` | the image; for another system tool build `FROM` it and point this at yours |
| `TP_HOME` | shell | `~/.cache/ticket-to-pr` | where runs and logs go |
| `TP_EDIT_CHECK` | file | `off` | `on`: after each edit or command of the building agent, the repo's own `scripts/check-repo.sh` runs in the box and the agent hears of each new problem at once ([The edit check](#the-edit-check)) |
| `TP_EXPLORE` | file | `off` | `on`: before the build of a ticket with no plan, a short session finds the code it needs and leaves the builder a note of at most 60 lines ([The explorer](#the-explorer)). Compare it with `TP_PLAN_EASY=auto` first |
| `TP_MEMORY_DIR` | shell | `$TP_HOME/memory` | where the lessons live: one `lessons.jsonl` per repo |
| `TP_LOCAL_MODEL_URL` | shell | none | `opencode` and `pi`: your model server ([agents](agents/README.md)), with `TP_LOCAL_MODEL_KEY` if it takes one |
| `TP_EXTERNAL_SECRETS` | shell | none | `external`: the names of env vars (space-separated) whose values the runner checks the commit and the PR for |
| `TP_EXTERNAL_WAIT` | shell | the agent timeout | `external`: seconds to wait for the agent outside the box |
| `TP_COPILOT_CONTINUES` | shell | `5` | `copilot`: its autopilot continuations per session |

Each container gets 3 GB in a 4 GB VM. When a repo asks for more, the runner restarts the VM with that plus 1 GB
for services (about a minute), unless another run is going: then it stops and says to run again when none is,
or to set a smaller `TP_BOX_MEMORY`. It never shrinks it; to shrink, run `colima stop ticket-to-pr`, then
`colima start ticket-to-pr --memory 4`. When the kernel kills a process in the gate's box for memory, the run
says so and names `TP_BOX_MEMORY`, whatever exit code the gate passed on, with the box's limit and the
VM's cores (and the limit, `TP_BOX_CPUS`, when set): build tools start a job per core, so more cores need more memory;
set `TP_BOX_CPUS` to give a box fewer. `doctor` warns when a box's cores (the limit, else the VM's) are
more than about 2 per GB of box memory, and fails when the limit is above the VM's cores.

**What fresh caches cost.** With `TP_GATE_CACHE=run` every gate attempt and red on base download the
repo's dependencies again: on uber-go/zap about 490 MB and 85 s per gate run, against 5 s with a warm cache.
`TP_GATE_CACHE=shared` (and `TP_AGENT_CACHE=shared` for the agent) buys that time back, but then each run
trusts whatever earlier runs' tests or agents left in the volume: one hostile ticket can plant code that later
tickets in that repo run (each repo has its own volume). Keep `run` unless you trust every ticket in the repo.
