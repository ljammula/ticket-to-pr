# Hard set (Dec 17)

Five real merged commits from public repos, each a coordinated change across several source files,
picked by the fixed rule in `selection.md` before any arm ran. Each `tasks/<id>.json` holds the
repo, the commit, its parent and a ticket written by hand from the commit's diff (behaviour and the
public names the commit's tests call; no code, no test names). The commit's own tests are the hidden
tests: neither arm sees them.

| id | repo | stack | gold source files |
|---|---|---|---|
| kong-d6ade55d | alecthomas/kong | Go | 5 |
| validator-b599053e | go-playground/validator | Go | 6 |
| click-7a81527c | pallets/click | Python | 4 |
| starlette-38f8999a | encode/starlette | Python | 4 |
| h3-ce221eac | unjs/h3 | Node | 2 (3 counting a benchmark file) |

Run it with any model, same model in both arms:

```bash
export TP_HOME=~/.cache/ticket-to-pr TP_MODEL=sonnet
eval/hard/run.sh prepare                    # clones, prepare.sh, validate.sh (once)
for n in 1 2 3; do for id in $(cd eval/hard/tasks && ls | sed 's/.json$//'); do
  eval/hard/run.sh factory "$id" "$n"; eval/hard/run.sh bare "$id" "$n"; done; done
eval/hard/run.sh compare
```

The Dec 17 run (Opus, agents driven from a cloud sandbox with `--agent external`) and its numbers
are in the design Doc.

## Memory arms (TP_MEMORY, `local/lib/memory.sh`)

`factory-mem` runs the factory with `TP_MEMORY=on`, its lessons store emptied for each task and
trial, so no trial learns from another trial of the same ticket. `factory-noise` shows the same
number of notes from another repo (`noise.jsonl`), unchecked: a control for more text in the prompt.
This set has one ticket per repo, so these arms test only the second attempt's note (what the first
attempt changed and which checks stopped it); a ticket that passes on its first attempt is the same
in all three. Lessons carried from one ticket to the next need tickets in a row from one repo.

```bash
for n in 1 2 3; do for id in $(cd eval/hard/tasks && ls | sed 's/.json$//'); do
  eval/hard/run.sh factory-mem "$id" "$n"; eval/hard/run.sh factory-noise "$id" "$n"; done; done
eval/hard/run.sh compare --a factory-mem --b factory
eval/hard/run.sh compare --a factory-mem --b factory-noise
```

Each factory run's `result.tsv` says `memory`, `lessons_shown`, `lessons_retired` and `lessons_written`.

## Best of N arm (TP_BEST_OF, `local/lib/bestof.sh`)

`factory-best` runs the factory with `TP_BEST_OF=${EVAL_BEST_OF:-3}`: three attempts at once, and the one the
runner's own checks pick (gate, red on base, agreement, guard warnings, size) is scored on the hidden tests, as
`factory` is. The run folder holds every attempt; `bestof.tsv` says which passed the gate and which was picked. A
trial where the pick fails the hidden tests but another passing attempt would not reads as a selection miss, not a
generation miss once the other passing attempts are scored too (`eval/score.sh <task> <run>/attempt-<k> factory-best-k#<n>`;
each attempt folder is a run folder). Its spend covers every attempt (`compare.py` prints attempts and tokens per
attempt).

```bash
for n in 1 2 3; do for id in $(cd eval/hard/tasks && ls | sed 's/.json$//'); do
  eval/hard/run.sh factory-best "$id" "$n"; done; done
eval/hard/run.sh compare --a factory-best --b factory
```
