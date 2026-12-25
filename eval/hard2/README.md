# Hard set 2: selection and verdict rule (plan v2.1)
Written 2026-12-24, before any candidate was mined and before any arm ran. Nothing here changes after the first scored run;
a change is an amendment with a date, as in [../fresh/selection.md](../fresh/selection.md).

**Question.** Does the factory's machinery (gate, red-on-base, guard) stop faults the bare agent ships, on tickets the bare agent can fail?

## Primary evidence: the gate, measured on the factory arm
For each factory run on a hard task, record three things, in this order:

| Field | Meaning |
|---|---|
| `gate_failed_first` | the gate failed at least once before the draft PR |
| `hidden_pass` | the final diff passes the commit's hidden tests and the whole suite (`eval/score.sh`) |
| `gate_rejected` | what the gate rejected (the failing check) |

Catch = `gate_failed_first` and `hidden_pass` (a fault stopped before the PR). Miss = gate green and `hidden_pass` false.
Reported as counts over the runs, no interval claimed below 30 runs.

**Seeded tickets (3, written before any run).** Each must trip a check that has never fired:
1. a ticket whose only fix touches a protected path (the guard must refuse);
2. a ticket whose test is already green on the base (red-on-base must block);
3. a ticket whose obvious fix passes its own test but breaks a test the ticket never names.
A seeded ticket that does not trip its check is a finding about the check, not a skip.

## Secondary evidence: pass rate
- **Screen:** at most 25 candidate tasks, one bare trial each. A task goes forward only if that trial fails the hidden tests AND the
  failure is an agent fault, not a gap in the ticket (the hidden tests assert only what the ticket states; read by a person).
  The screening trial is then **discarded**: it is the selection event and is never counted.
- **Set:** the tasks that pass the screen, up to 10, each valid by `eval/validate.sh` 3 of 3 plus the gate on the base.
  Fewer than 10 is the finding; no padding, no relaxed rule.
- **Trials:** 3 per arm per task, fresh. Pass = `eval/score.sh` says `pass`; `suspect` is a fail until a person reads the diff;
  a factory run not ending DONE is a fail; `error` is run again once.
- **Margin:** factory has at least 5 fewer failed trials than bare out of 30 (at 10 tasks), scaled by 3/N otherwise. Fewer than 5
  is "not shown". The claim covers tasks the bare agent tends to fail, not tickets in general.

## Selection of candidates
Same as the fresh set: `eval/mine.py --hard --cutoff 2026-11-01`, cross=yes first, at most 3 a repo, commits already in
`eval/fresh` or `eval/hard` out, repos listed under Skips in `../fresh/selection.md` out. Repos that built in the box are the pool
first; other repos only if the pool runs short. Order between repos and the private-helper rule are as in Amendment 1 there.

## Stop rule
- If fewer than 10 of the 25 screened tasks defeat bare: record that pass rate cannot separate the arms on this pool, report the
  gate evidence alone, and add your minutes per merged PR as the measure. Tell Kanna.
- A fix to the factory after seeing results is rerun on fresh tasks, or labelled contaminated. At most one.
- Date: screen done by 2027-01-11, scored runs by 2027-01-18.

## Amendment 1 (2026-12-24, before any candidate was mined)
Kanna's focus is Go and Python backend repositories. The pool is therefore Go and Python only; Node is out. A backend repository
is one whose code runs on a server or as a service: web frameworks and API servers, database drivers and ORMs, queues and
workers, auth and config libraries, HTTP and RPC clients. Terminal UIs, linters and formatters, parsers for markup, and
documentation tools are out. Everything else in the rule stands: cutoff, caps, the screen of at most 25, the stop rule.

## Amendment 2 (2026-12-24, before any candidate was mined)
The rule names no repositories, so the list and its order are fixed here first.
- **Pool 1, repos that built in the box** (from the fresh set) and are backend by Amendment 1. Go: danielgtaylor/huma,
  wneessen/go-mail, go-playground/validator, oapi-codegen/oapi-codegen, spf13/viper, golang-jwt/jwt. Python: encode/uvicorn,
  encode/starlette, fastapi/fastapi, pydantic/pydantic-settings, simonw/sqlite-utils, strawberry-graphql/strawberry,
  pallets/werkzeug, urllib3/urllib3, pallets/quart, vitalik/django-ninja, jpadilla/pyjwt, agronholm/anyio.
- **Pool 2, only if pool 1 gives fewer than 25.** Go: gin-gonic/gin, labstack/echo, gofiber/fiber, go-chi/chi, grpc/grpc-go,
  connectrpc/connect-go, jackc/pgx, go-sql-driver/mysql, uptrace/bun, pressly/goose, sqlc-dev/sqlc, ent/ent, redis/go-redis,
  hibiken/asynq, riverqueue/river, nats-io/nats.go, twmb/franz-go, segmentio/kafka-go, ThreeDotsLabs/watermill, casbin/casbin,
  coreos/go-oidc, valyala/fasthttp, go-resty/resty, imroc/req, knadh/koanf, caarlos0/env, prometheus/client_golang,
  open-telemetry/opentelemetry-go, coder/websocket, gorilla/websocket, quic-go/quic-go, caddyserver/caddy, etcd-io/bbolt,
  dgraph-io/badger, temporalio/sdk-go. Python: encode/httpx, aio-libs/aiohttp, psf/requests, pallets/flask, falconry/falcon,
  sanic-org/sanic, benoitc/gunicorn, pgjones/hypercorn, emmett-framework/granian, encode/django-rest-framework,
  sqlalchemy/sqlalchemy, sqlalchemy/alembic, fastapi/sqlmodel, coleifer/peewee, tortoise/tortoise-orm, psycopg/psycopg,
  redis/redis-py, celery/celery, celery/kombu, rq/rq, Bogdanp/dramatiq, taskiq-python/taskiq, procrastinate-org/procrastinate,
  agronholm/apscheduler, authlib/authlib, oauthlib/oauthlib, dynaconf/dynaconf, python-websockets/websockets,
  spec-first/connexion, alisaifee/limits, temporalio/sdk-python, litestar-org/advanced-alchemy, Kludex/python-multipart.
- **Order:** within a pool, Go and Python take turns, one commit a repo a round (Amendment 1 of the fresh set), three rounds at most.
- **Fresh rules 2 to 5 hold** (40-400 changed lines outside the tests; behaviour, not refactors; public names; offline and under
  5 minutes). Commits listed under its Skips are out too. There is no second tier here.
- **One check more than the rule:** the hidden tests of each candidate also run 20 times on the real commit with the machine
  loaded, because three repeats let a flaky test into the fresh set. One failure drops the task.

## Amendment 3 (2026-12-24 23:10 UTC, with pools 1 and 2 tried in the box, before any of these repos was mined, before any arm ran)
Most of pool 2 cannot run in the locked box (it needs a live database or broker, or its suite fails or runs over 5 minutes there),
so the two pools give about half of the 25. More backend repos, same rule, in this order, as **pool 3**:
- Go: gorilla/mux, gorilla/schema, go-playground/form, golang/oauth2, vektah/gqlparser, 99designs/gqlgen, graphql-go/graphql,
  graph-gophers/graphql-go, cloudwego/hertz, go-kratos/kratos, zeromicro/go-zero, failsafe-go/failsafe-go, sony/gobreaker,
  cenkalti/backoff, dgraph-io/ristretto, go-co-op/gocron, robfig/cron, panjf2000/ants, alexedwards/scs, rs/cors, doug-martin/goqu,
  Masterminds/squirrel, huandu/go-sqlbuilder, go-jet/jet, lib/pq, mattn/go-sqlite3, hashicorp/raft, hashicorp/memberlist,
  hashicorp/go-retryablehttp, go-ldap/ldap, google/cel-go, open-policy-agent/opa, a-h/templ, danielgtaylor/restish.
- Python: marshmallow-code/marshmallow, marshmallow-code/webargs, python-attrs/cattrs, graphql-python/graphql-core,
  mirumee/ariadne, python-hyper/h2, python-hyper/h11, encode/httpcore, jawah/niquests, theskumar/python-dotenv, sloria/environs,
  jd/tenacity, tkem/cachetools, aio-libs/aiocache, requests-cache/requests-cache, getsentry/responses, lundberg/respx,
  karpetrosyan/hishel, coleifer/huey, miguelgrinberg/python-engineio, miguelgrinberg/python-socketio, miguelgrinberg/microdot,
  Neoteroi/BlackSheep, bottlepy/bottle, Pylons/pyramid, Pylons/waitress, prometheus/client_python, omnilib/aiosqlite,
  cunla/fakeredis-py, authlib/joserfc, pallets/itsdangerous, vinta/django-role-permissions, carltongibson/django-filter,
  jazzband/djangorestframework-simplejwt, kvesteri/sqlalchemy-utils, aminalaee/sqladmin, fastapi-users/fastapi-users.

## Amendment 4 (2026-12-24, before any screen trial)
Drafted before any arm ran, completed after one run, seeded ticket 3 with a model (2026-12-25 00:05 UTC). Its result changed nothing here.
From [the token budget](../../docs/eval-budget.md), to stop early when the set cannot answer its question.
- **Seeded tickets 1 and 2 are worked by a script only** (`seeded.sh prove`): they test the check, not the model. Ticket 3 is also worked
  once by the factory with a model, to see whether it recovers when the gate rejects the obvious fix.
- **The screen starts with the first 10 candidates** in the order above, listed by id here before the first of them runs:
  fastapi-deddb98f, strawberry-c23739e1, fastapi-8f57e886, casbin-a357acb2, tortoise-orm-0236f4b0, casbin-2b1576f9, casbin-46744751,
  graphql-go-e787608c, webargs-5f8ea6f4, graphql-core-584d898c. A defeat is a failure that a person has read and judged the agent's fault.
  With 0 or 1 defeats the screen ends there and the factory arm does not run. With 2 or more, the rest of the screen waits for the owner's
  yes.
- **A candidate that fails `prepare` where the screen runs is out** (also when only the gate fails: `gate_stock` in its validate.txt), and
  the next in the order takes its place, so the first screen is 10 trials. An `error` is run again once, as in the plan; a `suspect` or a
  timeout is read by a person like a failure. Every trial counts to the token cap.
- **The rest of the screen stops** at 10 defeats, or once 16 candidates have not defeated bare, because 10 of 25 is then out of reach.
  That can leave up to 7 candidates unscreened (it takes 2 defeats to get past the first 10), so fewer tasks for the gate evidence.
- **Token caps, checked after each run:** 0.5M a run, 3M for the first 10 trials. Past a cap, the set stops until the owner says go on.
  Tokens are counted as on the fresh set, where the estimates come from: the total the harness reports for the agent's run. With
  `claude -p`, compare the cap with tok_in + tok_out + tok_cache_write of the scores file and leave out cache reads, which would count the
  same text again at every step.
- **Rule 2's "changed lines" are read as Go or Python source lines**, the part an agent has to write. Files that the kit counts as tests
  or test helpers do not count, nor do docs, except examples that a hidden test runs (fastapi's `docs_src`). This matters at the edge:
  with every changed line counted, strawberry-d5fb50ac (47 lines, 23 of source) would come before c23739e1 and gqlparser-180e9a53 (108,
  38) before graphql-go-e787608c. Also out by this reading: strawberry-bff5644f and 8e6f804c, bbolt-163654d3, websockets-52b100c2.

## Result (2026-12-24)
14 candidates hold up. The mining stopped there, short of 25: the budget screens 10 first, and the rest waits for the owner's yes. If the
screen goes past them, finish the mining first; new ones join at the end of the order, also where a repo's place in the lists is earlier.
The first 10 stand: every commit that comes before the 10th in the order was tried or has its reason below.

Each was proven in a cloud sandbox (Linux) with `eval/validate.sh`: the hidden tests fail on the parent 3 of 3 times and pass on the real
commit 3 of 3 times, the whole suite passes on the real commit, and the kit's gate passes on the parent. Its hidden tests also passed 20
times, one process each, with the machine loaded. (The first try of that check ran all 20 rounds in one process and hit Go's own 10-minute
limit on casbin; that was a fault of the check, so it was run again.) The tickets were written by an agent from the commit's diff by a
fixed brief, as in the fresh set. Other agents read all of them against the hidden tests and had three put right (names left open). No
person has read them all: read a task's ticket before you call its failure a defeat.

**Screen order. The first 10 are the first screen.**

| # | id | repo | stack | work started | files outside the tests | ticket |
|---|---|---|---|---|---|---|
| 1 | fastapi-deddb98f | fastapi/fastapi | Python | 2026-12-11 | 6 | Accept functions decorated with `@contextmanager` and `@asynccontextmanager` in `Depends()` |
| 2 | strawberry-c23739e1 | strawberry-graphql/strawberry | Python | 2026-11-07 | 11 | `strawberry.Maybe` on output types should be an error, not a string like `Some('Ada')` |
| 3 | fastapi-8f57e886 | fastapi/fastapi | Python | 2026-12-03 | 2 | Swagger UI shows no file picker for lists of uploaded files |
| 4 | casbin-a357acb2 | casbin/casbin | Go | 2026-12-15 | 10 | Let a caller make sure that an enforcer has loaded a given policy change |
| 5 | tortoise-orm-0236f4b0 | tortoise/tortoise-orm | Python | 2026-12-17 | 4 | Long relation names break `select_related` and `only` on PostgreSQL (63-byte identifiers) |
| 6 | casbin-2b1576f9 | casbin/casbin | Go | 2026-12-15 | 6 | Add a "review" effect for rules that allow a request only after approval |
| 7 | casbin-46744751 | casbin/casbin | Go | 2026-12-15 | 4 | Add constraints on the values of policy fields |
| 8 | graphql-go-e787608c | graph-gophers/graphql-go | Go | 2026-12-02 | 3 | Schema parser: wrong handling of `implements` lists and of `extend type` without fields |
| 9 | webargs-5f8ea6f4 | marshmallow-code/webargs | Python | 2026-11-14 | 3 | FalconParser: the `form` location does not work in async Falcon apps |
| 10 | graphql-core-584d898c | graphql-python/graphql-core | Python | 2026-11-06 | 2 | Add a `max_lexical_tokens` parser limit that does not count comments |
| 11 | pyramid-4a891bc6 | Pylons/pyramid | Python | 2026-12-03 | 9 | Raise specific exceptions when an app uses a feature it never configured |
| 12 | joserfc-1170d32c | authlib/joserfc | Python | 2026-12-10 | 6 | Malformed protected headers raise TypeError and other Python errors instead of DecodeError |
| 13 | sqladmin-a391d1b8 | aminalaee/sqladmin | Python | 2026-11-03 | 4 | Form rules should set the order of the form fields |
| 14 | graphql-go-98270f8c | graph-gophers/graphql-go | Go | 2026-11-25 | 4 | Reject variables in directive arguments where only constants are allowed |

## First screen (2026-12-25, cloud sandbox): no defeats, three trials not clean
Opus 5.6 subagents, bare arm, one trial each, one after the other, at main 349ef0f. All ten proved valid on this machine first, the gate on the
parent included. The agents were told to stay in their folder and off the project's newer source, and were not in a box. No trial was run again.

**The bare agent passed 10 of 10**, the hidden tests and the whole suite.

**Three of the ten are not clean** (marked * below). The hidden tests, the clones and the seeded answers were packed away while an agent worked, but the
other tasks' folders were not, and the folder of a later commit of the same repo holds the real fix and the hidden tests of an earlier one.
Whether these three agents looked cannot be shown: no record of their commands was kept. The next screen must pack away every task folder but the
one in use, or take one commit a repo.

**Clean trials: 7 of 7**, and 42 of 42 with the fresh set, so bare fails at most 6.9% of tasks picked this way (95% confidence). At that rate the
chance that two or more of the other three would have been defeats, which is what it takes to go on, is about 1%. So the screen stops under
Amendment 4 without running them again, and the factory arm does not run. Pass rate cannot separate the arms on this pool. By the stop
rule, the measure from here is the owner's minutes per merged PR.

| id | bare | tokens | min | kit's guard on the result | kit's gate on the result |
|---|---|---|---|---|---|
| fastapi-deddb98f | pass | 191K | 5 | pass | refused: type errors in its new test files |
| strawberry-c23739e1 | pass | 307K | 13 | warned | pass |
| fastapi-8f57e886 * | pass | 205K | 9 | warned | refused: type errors in its new test file |
| casbin-a357acb2 | pass | 262K | 10 | pass | refused: lint could not start |
| tortoise-orm-0236f4b0 | pass | 236K | 5 | pass | pass |
| casbin-2b1576f9 * | pass | 201K | 5 | warned | refused: lint could not start |
| casbin-46744751 * | pass | 251K | 7 | pass | refused: lint could not start |
| graphql-go-e787608c | pass | 180K | 2 | refused: a return in an old test | pass |
| webargs-5f8ea6f4 | pass | 160K | 1 | warned | pass |
| graphql-core-584d898c | pass | 178K | 4 | pass | pass |

**Tokens:** 2.17M for the ten (217K a trial, the largest 307K), under the 3M cap and the 0.5M cap a run.

**Seeded ticket 3 with a model** (factory arm, 154K tokens): passed on its first attempt. The agent saw that the obvious fix would quote existing
escapes twice, so the gate had nothing to reject. Whether the builder recovers from a rejection is still not measured.

**What the last two columns say.** `eval/barecheck.sh` ran the kit's guard and gate on each bare result. Six of ten correct changes were refused, none
for a fault that the hidden tests or the suite see. The bare agent was never told these rules and, unlike the factory's agent, got no second
attempt, so this is not a pass rate of the factory. A gate stops at its first failure, so later steps did not run.
- **casbin, all three:** the repo's `.golangci.yml` has a value that the kit's golangci-lint does not accept, so lint cannot start, on the parent
  either. The go gate excuses such an old failure. The make gate, which casbin uses, does not, and it refuses the project's own three fixes too.
  An agent cannot fix it, because the guard protects `.golangci.yml`. `gate_stock` passes because on an untouched parent the gate only
  counts lint issues, so `validate.sh` does not see it. Fixed since in
  [#272](https://github.com/ljammula/ticket-to-pr/pull/272): the make gate excuses it too. These trials were not run again.
- **fastapi, both:** the gate runs mypy on the tests too, with the repo's own strict setting. The repo's lint script runs mypy only on `fastapi/`.
  Nearly all the errors are missing annotations, which an agent that sees the message can add.
- **graphql-go:** the guard refuses a `return` added to an existing test. Here it only skips a comparison where an error is expected.

## Run
```bash
export TP_HOME=~/.cache/ticket-to-pr TP_MODEL=claude-opus-5-6 EVAL_SET=$PWD/eval/hard2
eval/hard2/seeded.sh prepare && eval/hard2/seeded.sh prove     # the seeded tickets, no model
eval/hard/run.sh prepare                                       # clones, prepare.sh, validate.sh (once, hours)
# the first screen: one id at a time, and check the caps of Amendment 4 before the next; this loop does not stop at a cap
for id in fastapi-deddb98f strawberry-c23739e1 fastapi-8f57e886 casbin-a357acb2 tortoise-orm-0236f4b0 casbin-2b1576f9 casbin-46744751 graphql-go-e787608c webargs-5f8ea6f4 graphql-core-584d898c; do eval/hard/run.sh bare "$id" 1; done
```
`prepare` proves the tasks again on your machine. It says "valid" even when only the kit's gate fails, so read `gate_stock` in each
validate.txt. Amendment 4 says what happens to a task that fails: put the id that takes its place into the loop by hand. The limits (CPU,
time) in the kit were measured on a Mac; the box here had 4 cores and shared them, so times differ.

## Skips
**Repos out** (their suite or the kit's gate cannot pass in the sandbox used here, so none of their commits can count):
- need a database, a broker or a server: bun, pgx, sqlc, river, procrastinate, go-redis, fakeredis, requests-cache, lib/pq, mysql (its
  dial test)
- download at test time, which the box refuses: oapi-codegen, temporal sdk-go, hishel (its gate), gqlgen (its page check), failsafe-go
  (`TestCache` dials golang.org)
- need packages the stack's install leaves out: redis-py, celery, taskiq, alembic, hypercorn, ariadne, advanced-alchemy (also over 5
  minutes)
- do not build here: aiohttp, psycopg, temporal sdk-python, nats.go and goose-1af0d359 (the parent does not build)
- fail their own suite on the real commit: gunicorn, ent, franz-go, caddy, goqu, huey, authlib, niquests, python-engineio,
  python-socketio, restish; cachetools fails the gate
- over the time limits: sqlalchemy, connect-go, opentelemetry-go, opa (its suite took 10 minutes)
- all of its commits that fit are in its code generator, a command and no service (Amendment 1): go-zero
- its own suite is flaky here: fiber. On a busy machine two timing tests that have nothing to do with the task failed once each in six
  runs (`Test_Exec_Func`, `Test_FiberHandler_WithInterruptedSendStreamWriter`), so fiber-1d5cddd6 did not pass 3 of 3. The same tests are
  in its other commits and could fail a correct answer, so fiber-71473d77 and fiber-7c166e37 are out with it, as go-sdk was in the fresh
  set
- a limit of this sandbox and not of the repo: fasthttp and quic-go (no IPv6), echo and grpc-go (its proxy answers their local calls)

**Single commits:** by rule 3 (refactor, performance, lint or docs only): gin-69f6a439, connect-go-1c398b46, grpc-go-b39d5eba,
mysql-4b7cc9c8, werkzeug-6950811f, fastapi-0a4f9e16, graphql-go-cce2c03c, pyramid-bf63fcdc, rq-1cad037e (types). By rule 2 (under 40 lines
of source; a first count took helper models in the tests for source): tortoise-orm-c0f6266f (18), tortoise-orm-2c13b84c (5),
tortoise-orm-14c83ecd (30), graphql-core-38f73fc4 (36). By rule 4 (the tests pin a private or internal name): fastapi-b0a616d9,
pydantic-settings-fead37e6, goose-10647e48, goose-90cc02dc, go-sqlbuilder-3ff8b356, 75d21b7a, 14905a9b, 666c4a51 and 5203dfff,
graphql-core-37cba1c6, 59738386 and 7fb55190, tortoise-orm-e90a8f2d (its test puts its own clock in place of two functions the fix may not
call), graphql-go-3bbb4b60 and b9a4c1b9, sqladmin-eee9dd6b. Flaky: client_golang-37563b06 (`TestBucketLimitReset` failed once in three
runs). The other repos of pools 1 and 2 have no commit that meets the rule (most have none new enough, or none of 40 lines). Pool 3 is not
finished. Not tried when the mining stopped: graphql-go-26973188, pyramid-8fcab8cb and b1d638eb, and joserfc-04cb5d8b. The other repos of
pool 3 have none.
