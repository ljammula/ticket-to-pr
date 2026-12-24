# Fresh set (Dec 24)

35 real merged commits whose work started on or after 2026-11-01, after the training data of Opus 5.6 and Sonnet 5.6
ends (Oct 2026), so neither arm can have learned an answer. Each `tasks/<id>.json` holds the repo, the commit, its
parent and a ticket; the commit's own tests are the hidden tests. How they were picked, with every skip:
[selection.md](selection.md). Margin and verdict rule, written before any run: [verdict.md](verdict.md).

**Status: run once, on Dec 24, with Opus 5.6. The verdict is "not shown"** ([Full run](#full-run-dec-24-cloud-sandbox)).

In a cloud sandbox (Linux), every task was proven both ways with `eval/validate.sh`: the hidden tests fail on the parent commit 3 of 3 times and pass
on the real commit 3 of 3 times, the whole suite passes on the real commit, and the kit's gate passes on the parent.
A ticket is a description of the behaviour, the public names and the messages the hidden tests need. Unlike the hard
set's, these tickets were written by an agent (Claude Opus 5.6, from the commit's diff, by a fixed brief) and checked
by script and by sample, not each read by a person: read a task's ticket before trusting a surprising result on it.

**Not all are hard.** 19 come from the hard tier (several source files, 60 to 800 changed lines) and 16 from the smaller
second tier, because too few hard commits are both this new and able to run in the locked box.

The checks ran in an image with the kit's pinned tools. `prepare` repeats them on your machine. Drop a task that fails
there before any arm runs, and say so with the result.

**The three stylelint tasks on a Mac (#229).** stylelint-bc78a053 failed there, and the other two contain the same test, so
update a kit from before Dec 25 first. `lib/__tests__/standalone-globs.test.mjs` has one case for a disk that ignores case and
one for a disk that does not, and picks by looking for its own path in capitals, `/WORK/LIB/...`. In the box `/work` is the
Mac's disk, which ignores case by default, but the `/` above it is Linux's, which does not: it found nothing, picked the
wrong case, and `mkdir C` beside `c` failed with `EEXIST`, on the untouched parent too. The box now shows such a disk at
`/WORK` as well, read-only, so the test finds itself and picks the right one. No test and no ticket changed. All three
validate on Linux, on an ordinary disk and on one made to ignore case; not yet rerun on a Mac, so read what `prepare` says
there. Only cli-e5a66f8c and packaging-7d0611d4 were ever validated on a Mac.

## Tasks

| id | repo | stack | work started | files outside the tests | ticket |
|---|---|---|---|---|---|
| kong-0150584b | alecthomas/kong | Go | 2026-12-11 | 7 | Make env lookup a resolver, and let resolvers fill positional arguments |
| huma-40fd0983 | danielgtaylor/huma | Go | 2026-11-17 | 3 | Request bodies can carry values that validation never sees |
| bubbletea-a9a8067a | charmbracelet/bubbletea | Go | 2026-12-01 | 4 | Notification click reports end up in the shell after the program exits |
| goldmark-39336a06 | yuin/goldmark | Go | 2026-12-07 | 3 | CJK line break strategies look at the wrong character next to inline nodes |
| cli-2e76c5ea | urfave/cli | Go | 2026-12-22 | 2 | Help and version flags ignore values that come from `Sources` |
| gojq-64f27baa | itchyny/gojq | Go | 2026-11-23 | 2 | Large integers and floats are compared inexactly |
| jsonschema-go-dba4dffe | google/jsonschema-go | Go | 2026-12-07 | 1 | Validating against a schema with a reference cycle crashes the process |
| goldmark-59663275 | yuin/goldmark | Go | 2026-12-13 | 3 | Support attributes on definition list terms |
| cli-e5a66f8c | urfave/cli | Go | 2026-12-22 | 1 | A wrapped `MultiError` exits with the first exit code instead of the last |
| pflag-eef4aa0c | spf13/pflag | Go | 2026-11-18 | 13 | Numeric flags report out-of-range values as if they were not numbers |
| go-pretty-17946cf4 | jedib0t/go-pretty | Go | 2026-12-20 | 2 | RenderHTML: wrong rowspans in headers and footers, and when row and column auto-merge meet |
| go-mail-54472a85 | wneessen/go-mail | Go | 2026-11-08 | 1 | RequestMDNToFormat and RequestMDNAddToFormat break on names with quotes or backslashes |
| goja-2eded47d | dop251/goja | Go | 2026-11-13 | 4 | Computed object keys call setters, nested array pattern defaults are rejected, and await fails in async arrows inside parameters |
| pflag-fa02ca0a | spf13/pflag | Go | 2026-11-17 | 1 | IPNetSlice flags should implement SliceValue |
| revive-f222b2fb | mgechev/revive | Go | 2026-12-10 | 2 | Rules give different results from run to run when a folder holds an external test package |
| packaging-f1c57155 | pypa/packaging | Python | 2026-11-16 | 4 | Pickles of `pylock` and `direct_url` objects from packaging 26.3 and older load as corrupted objects |
| beartype-45c7810e | beartype/beartype | Python | 2026-12-14 | 3 | Deprecate `BoolType`, `BoolOrNumberTypes` and `ScalarTypes` in `beartype.cave` |
| packaging-0efe21aa | pypa/packaging | Python | 2026-11-16 | 2 | Expose message, source and span on InvalidRequirement and InvalidMarker |
| sqlite-utils-2bac6c7f | simonw/sqlite-utils | Python | 2026-12-14 | 2 | Let callers inspect or change the new table before `transform()` and `extract()` swap it in |
| pydantic-settings-a69fa6f9 | pydantic/pydantic-settings | Python | 2026-12-04 | 1 | `SecretVersion` is ignored on nested fields, union members and type aliases (GCP Secret Manager) |
| sqlite-utils-c13cbe58 | simonw/sqlite-utils | Python | 2026-12-10 | 2 | Recording migrations: rough edges with missing folders, empty names, column case and f-strings |
| sqlite-utils-f8ad92f9 | simonw/sqlite-utils | Python | 2026-12-06 | 3 | `sqlite-utils memory` mixes up files when a made-up table name equals another file's name |
| pydantic-settings-775b12d3 | pydantic/pydantic-settings | Python | 2026-12-03 | 1 | An unreadable GCP secret breaks or blanks nested settings |
| pydantic-settings-9c470976 | pydantic/pydantic-settings | Python | 2026-11-30 | 1 | `env_parse_enums` loses enum members inside optional and union containers when name and value are equal |
| uvicorn-1796bd99 | encode/uvicorn | Python | 2026-11-29 | 3 | HTTP/2: shutdown cuts off responses that wait for the client's flow-control window |
| packaging-7d0611d4 | pypa/packaging | Python | 2026-11-10 | 2 | Markers: evaluate extra against a set of selected extras |
| fastapi-5f4f9c19 | fastapi/fastapi | Python | 2026-11-13 | 2 | Cancelling a request cuts off the cleanup of async `yield` dependencies |
| uvicorn-f2f65902 | encode/uvicorn | Python | 2026-12-01 | 8 | Add `--limit-connection-max-age` to close long-lived connections |
| h3-6ba6005f | unjs/h3 | Node | 2026-12-16 | 7 | Validation `onError` loses custom error details, and unhandled errors are logged twice |
| stylelint-0e2e4a5f | stylelint/stylelint | Node | 2026-12-14 | 3 | `declaration-block-no-redundant-longhand-properties` misses `border-width`, `border-style` and `border-color` |
| stylelint-bc78a053 | stylelint/stylelint | Node | 2026-12-10 | 3 | `selector-no-unmatchable` wrongly reports `:only-child` on view transition pseudo-elements |
| stylelint-ca4f2898 | stylelint/stylelint | Node | 2026-12-07 | 4 | `color-function-alias-notation`: add `except: ["with-alpha-component"]` |
| markdown-it-f208ed64 | markdown-it/markdown-it | Node | 2026-12-20 | 12 | A link reference definition should leave the paragraph open |
| h3-98e6de0d | unjs/h3 | Node | 2026-12-11 | 8 | Cached routes lose or repeat list headers, and quoted `Cache-Control` values are misread |
| h3-ba0c72ae | unjs/h3 | Node | 2026-12-08 | 2 | serveStatic should honour If-Match and If-Unmodified-Since |

## Run

```bash
export TP_HOME=~/.cache/ticket-to-pr TP_MODEL=claude-opus-5-6 EVAL_SET=$PWD/eval/fresh
eval/hard/run.sh prepare                    # clones, prepare.sh, validate.sh (once)
for id in $(cd eval/fresh/tasks && ls | sed 's/.json$//'); do
  eval/hard/run.sh factory "$id" 1; eval/hard/run.sh bare "$id" 1; done
eval/hard/run.sh compare
```

A model whose training data ends later than Oct 2026 needs a newer set: check its cutoff first.

## Full run (Dec 24, cloud sandbox)

Kit at e1c8679, Opus 5.6 subagents through `--agent external` in both arms, planning skipped, one trial an arm, scored by
the rule in [verdict.md](verdict.md).

**Verdict: not shown.** This run does not show that the factory is as good as the bare agent within 10 points.

| | factory | bare |
|---|---|---|
| tasks passed | 34 of 35 | 35 of 35 |
| hidden tests passed | 35 of 35 | 35 of 35 |
| tokens, 35 tasks | 7.67M (219K a task) | 7.15M (204K a task) |

Factory minus bare: -2.9 points, 95% interval -14.5 to +7.3 (paired Newcombe, the one that decides; its lower end is not
above -10). The paired bootstrap beside it says -9 to 0. Only bare passed one task, only the factory passed none.

**The one task that differs is a flaky test, not worse code.** On bubbletea-a9a8067a the factory passed the hidden tests,
then `TestProgramNotificationSupportMsg` failed in the whole-suite run. Its program sends a message and quits at the same
moment, and sometimes quits first. Run 800 times under load, that test fails on every version: 55 on the untouched
parent, 60 on the real fix, 60 on bare's code, 50 on the factory's. By the written rule it still counts as a fail, and it
was not scored again. It would not change much: without the task, 34 ties give -10.2 to +10.2, still not shown. With a
pass there, 35 ties give -9.9 to +9.9, as good, just.

**What it does say:**
- **These tasks are too easy to separate the arms.** 69 of 70 runs passed. On work this model gets right alone, a gate has
  nothing to catch: every factory run passed the gate on its first attempt, the guard refused nothing, and red on base
  blocked nothing. The factory cost 7% more tokens. The next set needs tasks the bare agent fails, not more like these.
- **Three validation repeats let a flaky test in.** A test that fails 7% of the time passes three repeats 80% of the time.
  Repeat the hidden tests many times, under load, before a task gets a place.

**Dropped, rerun, rescored:**
- ogen-8cb59733 is out for both arms, decided before any run was scored. Its race suite runs past the time limits here, so
  the kit's gate failed on the untouched parent twice, once with the machine to itself, and selection rule 5 (a suite
  under 5 minutes) does not hold. Bare had passed it. revive-f222b2fb, the one spare valid task, took its place. Counted as
  a factory fail instead, ogen would make it 33 against 35, -18.6 to +5.0, also not shown.
- The three h3 tasks' factory runs started again from clean: with several gates at once, a 5-second test timed out in the
  gate on the untouched parent, before any prompt was given.
- beartype-45c7810e was scored again in both arms: the disk filled while its dependencies installed.

**Tokens:** 15.55M in all: 14.82M for the 70 counted runs, 0.51M for four agents whose factory run never started (h3 and
ogen, above), 0.22M for bare's ogen run. No run passed 0.3M.

**Limits:** one trial an arm. Hidden tests were in a sealed archive while the agents worked, with a watcher on it, but the
agents were not in the box. Kit faults found on the way, not fixed here: the Python install and gate read a pinned line
such as `"name==1.0"` in `[dependency-groups]` as a group name (llm, datasette and black fail), the Go gate does not
compare `go build ./...` with the base (expr, minify), and `scripts/check.sh` in a work folder can fail on the kit's own
added files (sqlite-utils, h3) though the runner's gate passes.

**Without the three stylelint tasks** (left out on a Mac until #229 was fixed): factory 31 of 32, bare 32 of 32,
-3.1 points, -15.7 to +7.9. Also not shown.

## Pilot (Dec 24, cloud sandbox)

Opus 5.6 subagents through `--agent external`, planning skipped, one trial. Tokens are the total each agent's harness
reported. Both arms got the same ticket; "pass" is the hidden tests and the whole suite.

| task | factory | tokens | bare | tokens |
|---|---|---|---|---|
| kong-0150584b | pass | 286,998 | pass | 282,514 |
| huma-40fd0983 | pass | 240,447 | pass | 217,855 |
| h3-6ba6005f | pass | 240,557 | pass | 215,667 |
| packaging-f1c57155 | pass | 204,310 | pass | 221,078 |
| a2a-python-7df11c4c (dropped) | stopped at the gate | 182,892 | not scored | 158,237 |

- **Tokens:** 2.25M for the 10 runs, 0.225M a run, none near the 0.5M stop. On the four scored tasks the factory used 4%
  more than bare. 35 tasks in both arms are 70 runs: about 16M by this count, more when a gate fails and the factory tries again. The kit's own counter (`cost.tsv`), which counts cache reads too, may show more for the same work.
- **a2a-python** was dropped from the set after its run: its suite starts servers and gives them 3 seconds, which failed
  the factory's gate when the machine was busy. That is the task's fault, not an arm's. It was not replaced, to save
  tokens, so the pilot has four scored tasks, not five.
- **What it says about the answer: nothing yet.** Four ties are what two equal arms and two unequal ones would both
  often give. It does hint that the tasks are easy for this model. If both arms pass nearly everything, the
  best this set can show is a tie, and only just (`verdict.md`).
- **These rows do not count in the full run.** The brief changed after it (below), so those four tasks run again.

What the pilot found in the harness:
- The bare arm's box had `NO_PROXY` but not the lowercase `no_proxy`, nor `NODE_USE_ENV_PROXY`, that the factory's has, so a
  test calling its own local server could behave differently in the two arms. Fixed in `boxrun.sh`.
- The brief said "use no network yourself", which one bare agent read as "do not install the project's dependencies".
  `eval/hard/run.sh`'s own brief does not say it.
- The arms ran as the same user as the hidden tests, kept apart only by instruction. A watcher on the hidden folder
  recorded two sweeps over folder names and no hidden test opened. Run the full set with `--agent claude`, whose
  factory agent works in the box.
