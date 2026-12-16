# eval: the factory against a bare agent, on your own repos' history

Each task is a real commit: the agent gets the code before it and a ticket written from it, and is
scored by the commit's own tests, which it never sees. The same agent runs twice: once through the
factory (`local/run.sh --agent external`: kit, guard, gate, one retry, red on base) and once bare
(a plain clone and the ticket). `compare.py` says whether the gap is real.

```bash
export TP_HOME=~/.cache/ticket-to-pr            # plus TP_UPSTREAM_PROXY / TP_CA_DIR if your network needs them
eval/mine.py ~/src/myrepo --max 40 > cand.jsonl  # commits changing code and tests together, 2-8 files, <=300 lines
# Pick one line, add "id", "type" (feature|bug), "title" and "ticket" (the markdown body), then:
eval/prepare.sh task.json tasks/<id>             # repo/ (base + kit), hidden/ (never shown), ticket.md
eval/validate.sh tasks/<id>                       # fail-to-pass x3, gold x3, and the stock gate on base
# Factory arm (the agent edits $run/work, then touches .ticket-done there):
local/run.sh --agent external --no-pr tasks/<id>/repo tasks/<id>/repo/backlog/<id>.md
eval/score.sh tasks/<id> "$(ls -td $TP_HOME/runs/*-<id> | head -1)" factory
# Bare arm:
git clone -q tasks/<id>/repo arm-bare; cp tasks/<id>/ticket.md arm-bare.ticket.md   # the agent works in arm-bare/
AGENT_MINUTES=12 eval/score.sh tasks/<id> arm-bare bare
eval/compare.py tasks/*/
```

**Writing the ticket.** Write it as a good issue from the gold diff (`hidden/gold.patch`): the behaviour
wanted, the public names and signatures the hidden tests call (or they cannot compile), acceptance
criteria. No code, no test names. Skip commits whose tests pin private helpers: no issue could ask for them.

**What score.sh does.** It puts every test file back as the base has it, drops test files the arm
added, lays the commit's test files on top, and runs the hidden tests (`test_cmd`, as red on base
does) and the suite of the touched Go packages, or the whole Python suite, in the kit's box. `pass`
needs both. Given a factory run folder, it scores what the factory shipped: the commit when the
run was DONE, else the untouched base. A gate the factory never passed is no PR.

**validate.sh's gate check** runs `--gate-only` on the untouched base. When it fails, that is the
onboarding cost of the repo: make the edit a person would in `.ticket-to-pr/kit/scripts/check.sh`,
note it in `onboarding.md`, rerun with `EVAL_GATE_ONLY=1`. Both results are kept.

**Limits.** It measures one thing: does the change pass tests a maintainer wrote for the same
issue. Not code quality, not review effort, not tests the agent wrote. The ticket text is written by
a person or an LLM from the answer, so it can leak or omit; read it before you trust a task. Hidden
tests can reject a correct change that chose another error message or name. A handful of tasks
proves nothing: compare.py prints the interval and says when n is too small. Tasks from public repos
may be in the model's training data; your private repos are the better test.
