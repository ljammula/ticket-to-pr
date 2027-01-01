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

**Dec 19 run** (best of 2, 2 trials, Opus 5.5 subagents through `--agent external`, a sandbox image with the same
pinned tools from other sources): the pick passed the hidden tests in 8 of 10 runs (h3, kong, validator and
starlette 2 of 2, click 0 of 2). Of the 20 attempts, 15 passed on their own; a passing attempt existed in 9 of 10
runs, so the pick lost one (click, trial 1: it took the attempt with fewer guard warnings, which failed). All 10 runs
ended DONE, where 2 single attempts would not have (one stopped as needs-human, one gate not judged). No two
attempts made the same change, so votes never decided. 4.49M agent tokens, 2.0 times a single-attempt run;
median 10.3 minutes a ticket. Details are in the design Doc.

```bash
for n in 1 2 3; do for id in $(cd eval/hard/tasks && ls | sed 's/.json$//'); do
  eval/hard/run.sh factory-best "$id" "$n"; done; done
eval/hard/run.sh compare --a factory-best --b factory
```

## Reproduce first (TP_TESTS_FIRST, `local/lib/repro.sh`)

The setting was called `TP_REPRO` until January 1, 2027. The December 19 runs below were made under that name, which still works.

The same factory arm with `TP_TESTS_FIRST=on`: a session writes tests from the ticket alone before the build, and the
build must make them pass. Run with `TP_TESTS_FIRST=on eval/hard/run.sh factory <id> <n>` (or set it in your config).

**Dec 19 run** (click and starlette only, the two tickets the factory missed on Dec 17; Opus 5.5 subagents through
`--agent external`, the sandbox image of the best of N run; tickets unchanged):

| ticket | before: factory, Dec 17 | reproduce first, Dec 19 |
|---|---|---|
| click | 2 of 3 (bare: 0 of 3) | 2 of 2 |
| starlette | 2 of 3 | 0 of 1 |

- **click:** both test-writing sessions named the case the ticket leaves open (whether an override that calls
  `super().consume_value` during parsing still warns), and both builders settled it the way the commit does.
  That case is what failed the factory on Dec 17 and bare in all three runs.
- **starlette:** the run failed the hidden test the Dec 17 miss failed: an understated `Content-Length` sent
  through a whole Starlette app wrapped in the middleware. The answer key checked that criterion, but only on
  the middleware around a bare ASGI app, where the build passed. A first pilot (stopped before its gate, because
  a key test failed the repo's type check and the builder was not allowed to touch it; fixed since) passed the
  hidden tests with its uncommitted code.
- **Cost:** 1.72M agent tokens in all, including the stopped pilot (0.41M). A run took 11 to 18 minutes and
  about 0.43M tokens, of which the test-writing session was 0.18 to 0.20M.
- **A second starlette try, the same day:** the test writer was told to test each criterion through the public
  entry point the ticket names, not only a part alone (branch `repro-entry-points`, not merged). It failed 4 hidden
  tests: the middleware wrapped around a whole Starlette app answered an over-limit body by raising instead of
  replying 413. The ticket names the middleware itself as the entry point, so the key tested it around a bare ASGI
  app again, where the build passed. 0.61M tokens, the review of the prompt change included. Starlette with
  reproduce first: 0 of 2 committed (the stopped pilot's code passed).
- Too few runs to claim a rate. What the step adds on its own shows on click: it turned an unclear ticket into a
  stated decision, where both arms had guessed wrong before.

**Dec 19 full set** (all five tickets, one run each, `TP_REPRO=on`, main at bf3ac71; same setup as above):

| ticket | before: factory, Dec 17 | reproduce first, full set |
|---|---|---|
| kong | 3 of 3 (after the lint fix) | pass |
| validator | 3 of 3 | pass |
| h3 | 3 of 3 | pass |
| click | 2 of 3 | pass |
| starlette | 2 of 3 | fail |

Every run passed the runner's gate on its first attempt, and every answer key passed as written. No ticket that
passed before got worse. Starlette failed the same hidden test again (an understated `Content-Length` through a
whole app wrapped in the middleware). With reproduce first, starlette is 0 of 3 committed runs today against 2 of 3
without it, so leave it off for tickets like it until that is understood. Click is 3 of 3 with it. 2.11M agent
tokens, about 0.42M a ticket; 9 to 17 minutes a ticket.

**Jan 1, the entry-point line** (#345: at least one test must go in the way a user would): the test-writing session
alone, no build, on starlette, two sessions with the prompt before #345 and two with it. One Opus model for all four
(newer than Dec 19's, so do not compare with the tables above), run as subagents with no kit installed. The Dec 19
miss was rebuilt by hand from the real fix: a whole app wrapped in the middleware answers 500, not 413, to an
understated or absent `Content-Length`, and only that hidden test fails. Decided before the runs: the line makes a
difference if both new keys catch it and no old key does; if neither new key does, stop.

| prompt | a test puts the middleware in a whole app | catches the Dec 19 miss |
|---|---|---|
| before #345 | 0 of 2 | 0 of 2 |
| with #345 | 2 of 2 | 0 of 2 |

- The line changed the tests but did not help here: both new keys add the middleware inside an app
  (`Starlette(middleware=[...])`), and the miss shows only with the middleware around the whole app.
- Two other planted mistakes (the app limit inside user middleware; a route limit that cannot raise the app's) were
  caught by all four keys.
- All four keys also fail on the real fix. The ticket says limits hold through `BaseHTTPMiddleware`; there, the real
  fix answers 500 when the app reads a body over the limit. So this ticket asks for more than its commit does.
- 0.72M agent tokens, 0.17 to 0.19M a session. Four sessions on one ticket show no rate.
- The repo's owner chose to keep the line (Jan 1). It has shown no gain so far.

