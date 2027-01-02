# ticket-to-pr

Write a ticket in markdown. An agent plans it, builds it and opens a draft PR. You review and merge.

```text
 you write           the runner, on your machine                        GitHub
+--------+     +------------------------------------------+     +--------------------+
| ticket | --> | agent in a container: plan, then build   | --> | draft PR:          |
+--------+     | then your repo's own checks (the "gate") |     | you read and merge |
               +------------------------------------------+     +--------------------+
```

![A real run on a sample Go repo, 20x faster: the plan waits for you, then --approve builds it and the gate passes](docs/demo/demo.gif)

- **Agents:** Claude Code, Codex or GitHub Copilot on your own subscription; OpenCode or Pi with a model you serve.
- **Repos:** Go, Python and Node, or any repo whose checks run from a Makefile.
- **Runs on:** your Mac or Linux machine, or GitHub Actions.
- **Safe by default:** the agent gets no GitHub token, a code PR opens only after your repo's checks pass, and nothing
  merges without you. On your machine it works in a container, away from your files and keys.

## Install

In the repo you want to use it on:

```bash
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
gh auth login                  # it opens PRs as you
```

On a Mac this installs what is missing (it needs Homebrew). On Linux, bring
[docker, git, python3, jq and gh](local/README.md#on-linux). The kit goes in `.ticket-to-pr/kit/`, ignored by git. A repo that
already has a `scripts/check.sh` in git gets the kit's files in the repo instead: [INSTALL.md](INSTALL.md) says what to do then.

Sign in one agent, once per machine, in your own terminal:

| Agent | Sign in |
|---|---|
| Claude | `claude setup-token`, then `security add-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN -w` and paste the token |
| Codex | `codex login` |
| Copilot | [A GitHub App](docs/copilot-app.md), or a fine-grained token with only **Copilot Requests** saved as `COPILOT_GITHUB_TOKEN` the same way ([steps](local/agents/copilot.sh)) |

Linux has no keychain: put `export CLAUDE_CODE_OAUTH_TOKEN=<token>` (or `COPILOT_GITHUB_TOKEN`) in
`~/.config/ticket-to-pr.env`, run `chmod 600` on it, and source it from `~/.bashrc`.

Then check the setup:

```bash
ticket-to-pr doctor            # every problem comes with its fix
ticket-to-pr --gate-only       # your repo's checks, in the container: must end in GATE PASSED
```

`command not found`? Add the `PATH` line that the install printed and open a new terminal, or run `~/.local/bin/ticket-to-pr`.

If the checks are not the right ones, edit `.ticket-to-pr/kit/scripts/check.sh`. To share the setup with a team, or to
run on GitHub Actions, follow [INSTALL.md](INSTALL.md).

**Or let your agent install it.** Paste this into Claude Code, Codex or Copilot:

> Install ticket-to-pr on this repo by following https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md.
> Leave the sign-ins to me. Tell me what you set up; if you open a PR, do not merge it.

## Run a ticket

1. **Write it.** Copy `.ticket-to-pr/kit/backlog/TEMPLATE.md` to `backlog/T-001-short-name.md` and fill it in, with
   `status: ready`. Or start from a GitHub issue: `ticket-to-pr --issue 42`.
2. **Run it:** `ticket-to-pr T-001`
3. **Read the plan.** Medium and hard tickets stop at `PLAN READY`. Edit the plan files it names if you want, then
   `ticket-to-pr --approve T-001`. Easy tickets skip this.
4. **Review the draft PR.** To change something, comment on the PR, then `ticket-to-pr --revise T-001`.
   When you are happy: `gh pr ready <n>`, and merge.

`ticket-to-pr status` lists what is running and what waits for you, in every repo.

> A draft PR still runs your repo's CI on the agent's code unless the jobs skip drafts.
> `ticket-to-pr doctor` names the jobs that don't: [CI and drafts](docs/github-actions.md#ci-and-drafts).

## Ask your agent to run it

The install adds a `ticket-to-pr` skill for Claude Code, Codex and Copilot. Say:

- "Run T-003 with ticket-to-pr."
- "Write a ticket for this and run it with ticket-to-pr."
- "What is waiting for me in ticket-to-pr?"

The agent starts the run, shows you the plan, waits for your "go" and gives you the PR link. It does not do the ticket's work
itself. Codex has to run the command outside its sandbox: approve that when it asks. For any other agent, point it at
[the skill](skills/ticket-to-pr/SKILL.md) or `ticket-to-pr --help`.

## How a ticket ends

Each ticket ends with one of these lines. The run's total comes after them.

| The line starts with | Do this |
|---|---|
| `PLAN READY`, `PLAN WAITING`, `PLAN REVISED` | Read the plan, then `ticket-to-pr --approve <id>`. Or write what to change in the plan folder's `feedback.md` and run the ticket again. A plan in a PR (`--plan-pr`) is built once the PR has the label `plan-approved`. |
| `DONE` | Review the draft PR. |
| `ALREADY BUILT` | The ticket has an open PR: review it, or comment and `--revise`. |
| `NO CHANGE`, `NEEDS HUMAN` | No new PR. Read the agent's answer or question under the line. |
| `NOT DONE` | Read the reason and the run folder it names. Fix the ticket, or what the reason names, and run it again. |
| `BASE GATE FAILED` | Your checks already fail on the default branch. Fix that first. |

All of them: [local/README.md](local/README.md#how-a-run-ends).

## Common options

| Option | Effect |
|---|---|
| `--agent codex`, `--model <name>` | another agent or model (default: `claude`, its own model) |
| `--no-pr` | stop after the commit |
| `--plan-pr` | put the plan in a draft PR, for a coworker |
| `--learn` | open a draft PR with [rules learned from your merged PRs](docs/rules-and-skills.md#propose-rules-from-merged-prs); add `--no-pr` to preview |
| `TP_REVIEW_AGENT=codex` | a second agent reviews each change before the PR opens |
| `TP_BEST_OF=3` | build three times, keep the best; about three times the tokens |

To always use an agent, model or reviewer, set `TP_AGENT`, `TP_MODEL` or `TP_REVIEW_AGENT` in `~/.config/ticket-to-pr/config`,
or per repo in `.ticket-to-pr/config`. `TP_BEST_OF` goes only in front of the command, and a settings file with it stops every
run. [Every setting](docs/settings.md).

## What the agent can reach

On your machine, the container has the ticket's clone and a short list of hosts: package registries, the agent's own model API and what you
add in `.ticket-to-pr/allow-hosts`. It has no keys, no home folder and no GitHub token. Claude's and Codex's sign-ins stay
outside it; Copilot's is inside. On GitHub Actions there is no container: the agent runs as its own user behind the same kind
of network lock, and it holds its own sign-in. Details and limits: [docs/safety.md](docs/safety.md).

## Limits

- The PR can be wrong. The checks catch a lot, not everything: you are the last check.
- On GitHub Actions there is no plan step.
- Tested on a Mac with Colima and on Linux with native Docker. With Docker Desktop, first run
  `bash ~/.ticket-to-pr/tests/egress-live.sh`; its last line must start `0 failed`.
- It does not make the agent smarter. On 35 tasks it passed 34, and the same agent on its own 35. What it adds is the
  container, the checks and the draft PR: [results](eval/fresh/README.md).

## More

| To | Read |
|---|---|
| install for a team or on Actions, update, uninstall | [INSTALL.md](INSTALL.md) |
| use every command | [local/README.md](local/README.md) |
| change a setting | [docs/settings.md](docs/settings.md) |
| teach it your repo's rules, skills and checks | [docs/rules-and-skills.md](docs/rules-and-skills.md) |
| know what is checked before a PR opens | [docs/checks.md](docs/checks.md), [docs/gate.md](docs/gate.md) |
| change the kit itself | [AGENTS.md](AGENTS.md) |

## Something wrong?

[How to open an issue](CONTRIBUTING.md), and have ticket-to-pr fix it.

## License

[Apache-2.0](LICENSE). The rpi skill in `local/vendor/rpi/` is HumanLayer's, under its own [MIT license](local/vendor/rpi/LICENSE).
