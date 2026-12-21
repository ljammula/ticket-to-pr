# Easy/medium set (Dec 20)

Six small real commits (2-5 files, 40-200 changed lines, code and tests together) from public repos, picked by the
fixed rule in `selection.md` before any arm ran. Each `tasks/<id>.json` holds the repo, the commit, its parent and a
ticket written by hand from the commit's diff. The commit's own tests are the hidden tests.

| id | repo | stack | change |
|---|---|---|---|
| cobra-ad460ea8 | spf13/cobra | Go | `NoDuplicateArgs` validator |
| cli-12b8bd94 | urfave/cli | Go | `time.Duration` positional arguments |
| toml-6a671b23 | BurntSushi/toml | Go | array depth limit, `MaxTableNesting` renamed `MaxDepth` |
| marshmallow-f07eadc8 | marshmallow-code/marshmallow | Python | `validate.Email` accepts IDNs |
| structlog-0eef50d9 | hynek/structlog | Python | `is_enabled_for`, `get_effective_level` on the stdlib `BoundLogger` |
| todo-d1e86487 | ljammula/todo-kafka-service | Go | `limit` on `GET /todos/durable` |

`marshmallow-v2-f07eadc8` is the same commit with a corrected ticket (see below). Node ran with none: pathe and citty
fail the gate on their own base here (`pnpm test` formats the sandbox's `.pnpm-store`). attrs failed validation.
Every skip is logged in `selection.md`.

## Run

Per ticket and arm, with the plan made once and reused (`plan: review`, then `--approve`):

```bash
export TP_HOME=~/.cache/ticket-to-pr
eval/prepare.sh <task.json> <task-dir>                # then set `plan: review` in the ticket
local/run.sh --agent claude --model claude-sonnet-5-5 --no-pr <repo> <ticket>      # plan once
TP_REVIEW_AGENT=codex TP_REVIEW_MODEL=gpt-6-luna TP_LOCAL_MODEL_URL=http://host.docker.internal:8080/v1 \
  local/run.sh --approve --agent pi --model qwen4-35b-a3b --no-pr <repo copy> <ticket>
TP_REVIEW_AGENT=codex TP_REVIEW_MODEL=gpt-6-luna \
  local/run.sh --approve --agent claude --model claude-haiku-5-5 --no-pr <repo copy> <ticket>
EVAL_MODEL=<model> eval/score.sh <task-dir> <run folder> <label>
```

Each arm gets its own copy of the planned repo. Same plan, same reviewer, one trial each, one ticket at a time.

## Qwen4 against Haiku 5.5 (Dec 20)

Qwen4-35B-A3B (oQ4e, DFlash2 drafter, thinking budget 8192, sampling 1.0 / 0.95 / 20) served by oMLX on the Mac,
driven by the `pi` plug-in; Haiku 5.5 by the `claude` plug-in. Plans by Sonnet 5.5. Review by Codex `gpt-6-luna`,
which blocked nothing. Hidden tests, one run per cell:

| ticket | Qwen4 | min | out tokens | attempts | Haiku 5.5 | min | out tokens | attempts |
|---|---|---|---|---|---|---|---|---|
| cobra | pass | 4 | 22K | 1 | pass | 2 | 14K | 1 |
| toml | pass | 17 | 84K | 2 | pass | 4 | 28K | 2 |
| structlog | pass | 4 | 19K | 1 | pass | 2 | 16K | 1 |
| marshmallow | pass | 8 | 57K | 1 | **fail** (needs-human) | 1 | 23K | 1 |
| cli | pass | 9 | 42K | 1 | pass | 4 | 24K | 1 |
| todo | pass | 8 | 33K | 1 | pass | 5 | 26K | 1 |
| marshmallow, corrected ticket | pass | 6 | 39K | 1 | pass | 9 | 60K | 1 |

- **Passes as run:** Qwen4 6 of 6, Haiku 5 of 6. With the corrected marshmallow ticket both are 6 of 6.
- **Time:** over the seven runs in the table, Qwen4 took 56 minutes and Haiku 27 (50 against 18 on the six original
  tickets). Qwen4 was slower on every ticket but the corrected marshmallow.
- **marshmallow:** the first ticket's criterion 4 (everything accepted before stays accepted) contradicted
  criterion 2 (two hyphen-label addresses must be rejected; the base accepts them). Haiku checked the base, wrote
  no code and stopped. Qwen4 resolved it the way the hidden tests do. The corrected ticket names the two
  addresses as exceptions. A ticket's acceptance criteria must be checked against the base before a run.
- **toml:** the guard stopped Qwen4's first attempt for deleting `TestMaxTableNesting` instead of renaming it with
  the method; its retry took 12 of the 17 minutes.
- **Spend:** Qwen4 builds are not billed. Plans cost about $1.68 in all (shared by both arms); Haiku's builds about
  $0.22. The runner does not report the review's cost.
- **Memory:** the server is about 30 GB resident on a 96 GB Mac. The lowest whole-Mac memory level in the runs was
  57, swap stayed at 197 MB. The server's own peak was not sampled.
- Six tickets, one trial each: this shows Qwen4 handles small tickets, not that it matches Haiku.

## Qwen4 on the hard set (Dec 19-20)

The five hard tickets (`eval/hard/`), one run per case, serving settings not the same on every run: Qwen4 passed 4
of 5 (starlette failed), Haiku 5.5 4 of 5, Sonnet 5.5 3 of 5 shipped, Qwen3.8
3 of 5. On the tickets Qwen4 passed it took 20 to 42 minutes, 111K to 255K output tokens, about 97% prompt-cache
hits and about 120 tokens a second while generating. These figures come from the runs' notes, not from a rerun for
this page.
