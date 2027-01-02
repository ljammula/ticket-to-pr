# Agents

Each file here is one coding agent: `run.sh --agent <name>` loads `<name>.sh`. Nothing else in the runner names
an agent, so adding one takes one file here and one install line in `../Dockerfile`.

## The contract

An agent file defines four functions, called in this order once per ticket (`agent_prepare` twice: first as a trial, in a
subshell, where a `die` ends that ticket with its reason and the batch goes on):

| Function | Runs | Must |
|---|---|---|
| `agent_check` | on the Mac, before any ticket | `die "<what to run>"` if the sign-in is missing; export any env var the agent reads. |
| `agent_prepare <home> <run>` | on the Mac | Put the sign-in where the agent looks for it inside `<home>` (the container's `$HOME`); set `AGENT_ENV=(NAMES...)`, the env vars passed in, and `AGENT_HOSTS=(...)`, the hosts its model API needs (the network lock allows these to the agent only, never to the gate); `AGENT_OUTSIDE=1` if the agent works outside the box (the PR then says the lock held for the gates only). To keep the sign-in out of the box, also set `AGENT_RELAY=(<host> <sign-in variable> <API address variable> "<METHOD> <path>"... ["<Header>: <variable>"...])`: the box then gets a placeholder and the login relay's address in those variables, and none of `AGENT_HOSTS` (`local/lib/relay.sh`; it sends `Authorization: Bearer`, and each `<Header>` with that variable's value in place of the box's own). An agent that takes the address from its settings, not a variable, has `""` there and `$RELAY_ADDR` in `agent_command` (`codex.sh`). Write a sign-in file into `<home>` only when `relay_on` fails. `<run>` is a private folder for state. |
| `agent_command <prompt>` | on the Mac | Set `AGENT_CMD=(...)`: the command the container runs in `/work`, unattended, printing its log, exiting 0 when done and non-zero when it failed: any other exit than 0 ends the ticket `NOT DONE`. If `TP_MODEL` is set, pass it as the model flag. |
| `agent_secrets <home> <run>` (optional) | on the Mac, before `agent_finish` | Print, one per line, the literal secret values the sign-in holds (API key values passed in, token strings in the credential files it put in `<home>` or `<run>`); never log them. The runner refuses to commit or push a change, summary or PR body that contains one. `external` prints the env vars named in `TP_EXTERNAL_SECRETS`. |
| `agent_hook <hook dir> <home>` (optional) | on the Mac, before each session | Wire in the hooks (`local/lib/hooks.sh`): write any file the wiring needs into `<hook dir>`, which the box sees read-only at `/tp-hook`, and set `HOOK_BOX=(...)`, more docker arguments for the session; fail to go without. Then and in `agent_command`, `REFUSE_HOOK` is `/tp-hook`: before each tool call, `python3 -I /tp-hook/refuse.py stderr`, `copilot` or `text`, by how the CLI takes a hook's words, with the call as JSON on stdin (`tool_name`, `tool_input`, `cwd`). `EDIT_HOOK` is `/tp-hook` in a session with the edit check (`TP_EDIT_CHECK`), else empty: after each tool call, `edit_check.py` in the same way. Without this function the agent has neither; the guard and the gate check its work as ever. |
| `agent_usage <log> [<home>]` (optional) | on the Mac, after each session (and by `eval/score.sh` on an agent's own output, with no `<home>`) | Print one line, tab-separated: input tokens (those not read from or written to the prompt cache), output tokens, cache read, cache write, dollars; `-` for one the CLI does not give, nothing if it reported none. Read `<log>` (what the session printed: the box's, so through `jq` with strict types, numbers only; never fail the run) capped and streamed, never whole into memory: its last 1 GiB (`tail -c`), lines cut at 8 MiB, prefiltered with `grep`, summed with a streaming `jq` reduce; and, if the CLI writes its figures to a file, `<home>` only through `box_path_ok`. Have `agent_command` ask the CLI for them without changing what the agent does. The runner sums the sessions into `<run>/cost.tsv`, `result.tsv` and the PR (`local/lib/spend.sh`): tracked, never a limit. Without it the spend reads "not reported". |
| `agent_models <log>` (optional) | on the Mac, after each session | Print the models the CLI says it used, one per line, read from the log as `agent_usage` reads it. The runner cleans them and records at most 3 in `result.tsv` (`models_used`); without it that row says `unknown`. |
| `agent_finish <home> <run>` | on the Mac, after the last attempt | Remove the sign-in from `<home>`. Never copy anything from the box back to the Mac, a refreshed sign-in included: the box wrote it. If the agent refreshed its sign-in inside the container, tell the dev to sign in again on the Mac. Read and delete under `<home>` only through `box_path_ok` / `box_rm` (local/lib/egress.sh): the box can plant a link in any folder on the way. |
| `agent_login <args>` (optional) | on the Mac, from `ticket-to-pr login --agent <name>`, by the person | Sign in, for an agent whose own tool cannot make a sign-in fit for the container (copilot: a GitHub App's device flow). It runs on the Mac, never in the box; only the token it leads to goes in, through `AGENT_ENV`. |

The runner does the rest: the container (no keys, host environment, `/Users` or docker socket; a throwaway
`.git`; the timeout), the prompt (follow `AGENTS.md`, the `tdd` and `before-done` skills and the protected
paths; do not commit or push; write `.ticket-summary.md`), guard, gate, one retry, commit and PR.

An agent fits if it runs unattended from one prompt, reads `AGENTS.md` (or follows the prompt's pointer), and
keeps its sign-in in a file or env var, the only credential in the container.

## The agents here

| Agent | Sign-in inside the container | Set up once | Spend recorded (`cost.tsv`) |
|---|---|---|---|
| `claude` | none: a placeholder, the login relay holds `CLAUDE_CODE_OAUTH_TOKEN` (`TP_LOGIN_RELAY=off`: the token, model access only) | `claude setup-token`, then the keychain line in `claude.sh` | tokens and dollars (`--output-format json`: `usage`, `total_cost_usd`) |
| `codex` | none: a placeholder, the login relay holds the access token or API key (`TP_LOGIN_RELAY=off`: a copy of `~/.codex/auth.json`, never handed back; run `codex login` again if the run says the box refreshed it) | `codex login` | tokens (`--json`: `turn.completed` `usage`); no dollars |
| `copilot` | `COPILOT_GITHUB_TOKEN`: a GitHub App user token from an app with no permissions, renewed on the Mac each ticket (its refresh token stays in the keychain), or a fine-grained token with only **Copilot Requests** (classic and OAuth tokens reach your repos, so are refused) | `ticket-to-pr login --agent copilot <client id>` (macOS), or a token: the steps at the top of `copilot.sh` | tokens (`--usage-output-file`: `modelMetrics`); it bills premium requests or AI credits, so no dollars |
| `opencode` | none: a config file naming your model server (`TP_LOCAL_MODEL_URL`, `TP_MODEL`, optional `TP_LOCAL_MODEL_KEY`) | serve an OpenAI-compatible API (MLX, vLLM, llama.cpp, LM Studio, Ollama); measure it with `eval/` first | tokens and cost (`--format json`: `step_finish`); $0 for a model with no price |
| `pi` | none: a `models.json` naming your model server (the same `TP_LOCAL_MODEL_URL`, `TP_MODEL`, `TP_LOCAL_MODEL_KEY`); the repo's `.pi/` is not loaded | serve an OpenAI-compatible API with at least a 140K context (pi is told 108K of it, and 32K a reply); measure it with `eval/` first | tokens (`--mode json`: the replies' `message_end` `usage`); $0 for a model with no price |
| `external` | none: the agent works outside the box | anything else (an IDE agent, a person): edit `<run>/work`, then create `.ticket-done` there; the guard, gate and red-on-base still decide | not reported (`eval/score.sh` takes the agent's own output as `AGENT_LOG`) |

Any agent here but `external` can also be the reviewer (`TP_REVIEW_AGENT`, local/lib/review.sh): the same four
functions run for a second session in a box of its own, with `TP_REVIEW_MODEL` as its `TP_MODEL`. It must write
`.ticket-review.json` when the prompt asks, and its `agent_secrets` let the runner drop output that holds its sign-in.

When an agent fails with a refused host in `<run>/egress/summary.txt`, its CLI started using a new host: add it to
`AGENT_HOSTS` in its file, and say why in the commit.

## Adding an agent (aider, for example)

1. `../Dockerfile`: add its install to `AGENT_PACKAGES` (npm) or a `RUN` line; then `run.sh --rebuild`.
2. `<name>.sh` here, following `codex.sh` (sign-in in a file), `claude.sh` (in an env var) or `pi.sh` (a
   model you serve). Find its sign-in location, unattended flag and API hosts (`AGENT_HOSTS`) in its docs.
3. `SHOWN` in `../lib/skills.py`: the skill folders it lists by itself, if any. Add it to `tests/agents-live.sh`, which
   runs it against a stand-in model and shows it is told of the repo's skills.
4. Prove it: `run.sh --agent <name> --no-pr <repo> <ticket>`; check the Mac is still signed in.

Actions (`.github/workflows/ticket.yml`) has its own steps per agent: an added agent runs on the Mac only until
it gets one.
