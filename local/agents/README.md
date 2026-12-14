# Agents

Each file here is one coding agent (harness) the local runner can use: `run.sh --agent <name>`
loads `<name>.sh`. Nothing else in the runner names an agent, so adding one is one file here plus
its install line in `../Dockerfile`.

## The contract

An agent file defines four functions. The runner calls them in this order, once per ticket:

| Function | Runs | Must |
|---|---|---|
| `agent_check` | on the Mac, before any ticket | Stop with `die "<what to run>"` if the sign-in is missing. Export any env var the agent reads. |
| `agent_prepare <home> <run>` | on the Mac | Put the sign-in where the agent looks for it inside `<home>` (the box's `$HOME`), and set `AGENT_ENV=(NAMES…)`: env vars passed into the box. `<run>` is a private folder for state such as a copy to compare against. |
| `agent_command <prompt>` | on the Mac | Set `AGENT_CMD=(…)`: the command the box runs in `/work`, unattended, printing its log, exiting when done. |
| `agent_finish <home> <run>` | on the Mac, after the last attempt | Hand back a sign-in the agent refreshed inside the box, then remove the sign-in from `<home>`. |

What the runner does for every agent, so an agent file never does it:

- The box: no keys, no host env, no `/Users`, no docker socket, a throwaway `.git`, the timeout.
- The prompt: it tells the agent to follow `AGENTS.md`, the `tdd` and `before-done` skills and the
  protected paths, not to commit or push, and to write `.ticket-summary.md`.
- The guard (protected paths, deleted or skipped tests), the gate, one retry, the commit and the PR.

So an agent qualifies if it can run unattended from one prompt, reads `AGENTS.md` (or follows the
prompt's pointer to it), and keeps its sign-in in a file or env var. The sign-in is the only
credential inside the box.

## Adding an agent (pi, for example)

1. `../Dockerfile`: add its install to the `AGENT_PACKAGES` list (npm), or a `RUN` line, then
   `run.sh --rebuild`.
2. `pi.sh` here, following `codex.sh` (sign-in in a file) or `claude.sh` (sign-in in an env var).
   Find where the agent keeps its sign-in and its unattended flag in its own docs; for pi, its print
   mode and the auth file under `~/.pi/agent/`.
3. Prove it on the sandbox repo: `run.sh --agent pi --no-pr <repo> <ticket>`, and check that the
   Mac is still signed in afterwards.

The GitHub Actions workflow (`.github/workflows/ticket.yml`) has its own Claude and Codex steps; an
agent added here runs on the local runner only.
