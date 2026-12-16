# Agents

Each file here is one coding agent: `run.sh --agent <name>` loads `<name>.sh`. Nothing else in the runner names
an agent, so adding one takes one file here and one install line in `../Dockerfile`.

## The contract

An agent file defines four functions, called in this order once per ticket:

| Function | Runs | Must |
|---|---|---|
| `agent_check` | on the Mac, before any ticket | `die "<what to run>"` if the sign-in is missing; export any env var the agent reads. |
| `agent_prepare <home> <run>` | on the Mac | Put the sign-in where the agent looks for it inside `<home>` (the container's `$HOME`); set `AGENT_ENV=(NAMES...)`, the env vars passed in, and `AGENT_HOSTS=(...)`, the hosts its model API needs (the network lock allows these to the agent only, never to the gate); `AGENT_OUTSIDE=1` if the agent works outside the box (the PR then says the lock held for the gates only). `<run>` is a private folder for state. |
| `agent_command <prompt>` | on the Mac | Set `AGENT_CMD=(...)`: the command the container runs in `/work`, unattended, printing its log, exiting when done. If `TP_MODEL` is set, pass it as the model flag. |
| `agent_secrets <home> <run>` (optional) | on the Mac, before `agent_finish` | Print, one per line, the literal secret values the sign-in holds (API key values passed in, token strings in the credential files it put in `<home>` or `<run>`); never log them. The runner refuses to commit or push a change, summary or PR body that contains one. `external` prints the env vars named in `TP_EXTERNAL_SECRETS`. |
| `agent_finish <home> <run>` | on the Mac, after the last attempt | Remove the sign-in from `<home>`. Never copy anything from the box back to the Mac, a refreshed sign-in included: the box wrote it. If the agent refreshed its sign-in inside the container, tell the dev to sign in again on the Mac. Read and delete under `<home>` only through `box_path_ok` / `box_rm` (local/lib/egress.sh): the box can plant a link in any folder on the way. |

The runner does the rest: the container (no keys, host environment, `/Users` or docker socket; a throwaway
`.git`; the timeout), the prompt (follow `AGENTS.md`, the `tdd` and `before-done` skills and the protected
paths; do not commit or push; write `.ticket-summary.md`), guard, gate, one retry, commit and PR.

An agent fits if it runs unattended from one prompt, reads `AGENTS.md` (or follows the prompt's pointer), and
keeps its sign-in in a file or env var, the only credential in the container.

## The agents here

| Agent | Sign-in inside the container | Set up once |
|---|---|---|
| `claude` | `CLAUDE_CODE_OAUTH_TOKEN` (model access only) | `claude setup-token`, then the keychain line in `claude.sh` |
| `codex` | a copy of `~/.codex/auth.json`, never handed back; run `codex login` again if the run says the box refreshed it | `codex login` |
| `copilot` | `COPILOT_GITHUB_TOKEN`: fine-grained, only **Copilot Requests** (classic and OAuth tokens reach your repos, so are refused) | the steps at the top of `copilot.sh` |
| `opencode` | none: a config file naming your model server (`TP_LOCAL_MODEL_URL`, `TP_MODEL`, optional `TP_LOCAL_MODEL_KEY`) | serve an OpenAI-compatible API (MLX, vLLM, llama.cpp, LM Studio, Ollama); measure it with `eval/` first |
| `external` | none: the agent works outside the box | anything else (an IDE agent, a person): edit `<run>/work`, then create `.ticket-done` there; the guard, gate and red-on-base still decide |

When an agent fails with a refused host in `<run>/egress/summary.txt`, its CLI started using a new host: add it to
`AGENT_HOSTS` in its file, and say why in the commit.

## Adding an agent (pi, for example)

1. `../Dockerfile`: add its install to `AGENT_PACKAGES` (npm) or a `RUN` line; then `run.sh --rebuild`.
2. `pi.sh` here, following `codex.sh` (sign-in in a file) or `claude.sh` (in an env var). Find its
   sign-in location, unattended flag and API hosts (`AGENT_HOSTS`) in its docs (pi: print mode, auth under
   `~/.pi/agent/`).
3. Prove it: `run.sh --agent pi --no-pr <repo> <ticket>`; check the Mac is still signed in.

Actions (`.github/workflows/ticket.yml`) has its own steps per agent: an added agent runs on the Mac only until
it gets one.
