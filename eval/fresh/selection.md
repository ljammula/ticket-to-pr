# Fresh set: how tickets are picked
Written 2026-12-24 00:10 UTC, before any candidate was listed. Applied mechanically.

**Goal:** 35 tasks no current Claude model can have seen in training, so the factory and the bare agent are
compared on skill and not on memory.

**Cutoff.** Anthropic's models overview (read 2026-12-24) gives the training data cutoff as Oct 2026 for Opus 5.6 and
Sonnet 5.6, and Jun 2026 for Haiku 5.5 and Fable 5.2. A task counts as fresh when its work *started* on or after
2026-11-01: `mine.py --cutoff 2026-11-01` wants the commit's author date and committer date on or after that day and,
for a commit that names its pull request (`(#123)`), the earliest author date of that pull request's own commits too.
A pull request opened in September and merged in November was public before the cutoff, so it is out. A pull request
that cannot be read is out.

A commit qualifies when ALL hold:
1. `mine.py --hard --cutoff 2026-11-01` lists it (3-20 files, 60-800 changed lines, code and tests together, no
   dependency files, not a bump, source in 2 or more folders or 3 or more source files).
2. 40-400 changed lines outside the tests (the part an agent has to write), which bounds a run's tokens.
3. It adds or changes behaviour. Out: reverts, pure renames and moves, generated code, formatting, release commits.
4. A user-facing issue could ask for it: the hidden tests reach it through public names, output or errors that a
   ticket can state. Out: hidden tests that pin private helpers.
5. Its tests run offline, and its suite takes under 5 minutes in the box.

Second tier, used only when the first tier leaves a stack short: `mine.py` without `--hard` (2-8 files, up to 300
lines), with rules 2 to 5 unchanged.

**Order.** cross=yes first, then the newest. At most 3 tasks from one repo, so no project decides the result.
Aim: Go 15, Python 14, Node 6. A stack that runs short passes its places to the others.

**Skips** (each logged below with its reason): `validate.sh` fails (the hidden tests do not fail on the base 3 of 3,
or the commit does not pass 3 of 3); the stack's install or suite cannot run in the box (then every commit of that repo
is out); flaky or timing-dependent tests.

**No padding.** If fewer than 35 hold up, the set is that many. No rule is relaxed after candidates are listed.

**Tickets.** Written from the commit's diff before any arm runs: behaviour, the public names, signatures and messages
the hidden tests use, acceptance criteria. No code, no test names. Both arms get the same ticket.

## Amendment 1 (2026-12-24 00:26 UTC, after the first Go repos were mined, before any ticket was validated or any arm ran)
Three points the rule left open, settled the stricter way:
- **Order between repos:** one task from each repo first (its first qualifying commit), then a second round, then a
  third, until a stack fills. That spreads the set over as many projects as possible.
- **Commits already used:** `kong-d6ade55d` and `click-7a81527c` pass the cutoff but are in `eval/hard`, which the kit was
  tuned against, so they are out.
- **Private helpers (rule 4), checked by script:** a commit is out when its tests use a name that the commit itself
  adds outside the tests and that is private (a lower-case Go name, a Python name with a leading underscore). The
  ticket writer drops what the script cannot see: a private helper whose signature or result changed.

## Amendment 2 (2026-12-24 00:53 UTC, after 9 candidates were validated and one pilot ticket ran, before the added repos were mined)
Python and Node are filling slowly: the locked box cannot install many repos (reasons under Skips). Both stacks get
more repos, in this order, same rule, still at most 3 tasks a repo. No rule is relaxed. The pilot result played no part.
- Python: fastapi/fastapi, pydantic/pydantic-ai, pydantic/logfire, urllib3/urllib3, mkdocstrings/griffe, google/adk-python,
  marimo-team/marimo, stanfordnlp/dspy, a2aproject/a2a-python, koxudaxi/datamodel-code-generator,
  commitizen-tools/commitizen, copier-org/copier, wntrblm/nox, scrapy/scrapy, py-pdf/pypdf, jpadilla/pyjwt, pallets/quart,
  sphinx-doc/sphinx, vitalik/django-ninja, pdm-project/pdm
- Node: svg/svgo, nodemailer/nodemailer, sindresorhus/ky, npm/node-semver, stylelint/stylelint, jsdom/jsdom, websockets/ws,
  acornjs/acorn, terser/terser, immerjs/immer, lint-staged/lint-staged, mswjs/msw, sindresorhus/eslint-plugin-unicorn

## Note (2026-12-24 01:35 UTC): the second tier is open
With the repos whose suites cannot run here out, Go's and Python's first tiers leave their stacks short, so the second
tier (`mine.py` without `--hard`) is used for the repos already listed, as the rule above allows. Refactors, performance
work, documentation and test-only commits stay out (rule 3).

## Amendment 3 (2026-12-24 01:57 UTC, with 13 tasks validated and 4 pilot tickets scored, before the added repos were mined)
Python and Node run short even with Amendment 2, so their places pass to Go, as the rule says, and Go gets more
repos, in this order, same rule, both tiers, at most 3 tasks a repo: stretchr/testify, spf13/viper, spf13/pflag,
uber-go/zap, santhosh-tekuri/jsonschema, PuerkitoBio/goquery, golang-jwt/jwt, lestrrat-go/jwx, go-viper/mapstructure,
qax-os/excelize, mvdan/sh, dop251/goja, google/starlark-go, wneessen/go-mail, miekg/dns, jedib0t/go-pretty,
maypok86/otter, go-openapi/validate, rs/zerolog, samber/oops

## Amendment 4 (2026-12-24 02:45 UTC, with 18 tasks validated, before any arm ran on the tasks it drops)
- **The kit's gate must pass on the base.** On expr and minify, `go build ./...` fails on the untouched base (an
  examples folder with no main; a nested module whose `go.mod` needs a tidy). The gate judges `go vet` and lint against
  the base, but not the build, so it could never pass whatever the agent wrote: the factory would fail the task before
  it began. Those repos are out. This helps the factory's score, so read it with the result: on repos like these the
  kit does nothing until a person edits its gate.
- **Order:** Go is nearly full, so Python and Node candidates are validated first. More repos already on the lists
  above get a turn (pypdf, sqlite-utils, pydantic-settings, stylelint, ogen, sh and others).

## Amendment 5 (2026-12-24 08:56 UTC, during the full run, before any run was scored)
ogen-8cb59733 is out for both arms and revive-f222b2fb, the one valid task left over in the queue, takes its place. ogen
passed validation once, but its race suite then ran past the time limits in the kit's gate on the untouched parent, twice,
once with the machine to itself. That breaks rule 5 and Amendment 4. This helps the factory's score, since a gate that
fails on the parent is a factory fail, so the README gives the result both ways.

## Result (2026-12-24)
35 tasks hold up: 15 Go, 13 Python, 7 Node, from 21 repos, 19 of the first tier and 16 of the second. They are listed in [README.md](README.md). Places go in
the order the tasks were queued, so a valid task that came after the 35th is not in the set. Node has 7, one more than
the aim, because Python ran one short.

## Skips
**Repos out** (no commit of theirs can count here; "the box" is the kit's locked container):

- a2a-python: tests start servers with uv run within 3 seconds and time out here
- adk-python: its whole suite does not collect in the box
- black: the stack's install reads a pinned dependency as a group name (kit bug)
- chezmoi: tests call the GitHub API
- click: pager tests fail on the commit itself in the box
- copier: its suite fails in the box
- datasette: the stack's install reads a pinned dependency as a group name (kit bug)
- dspy: its tests need packages the stack install leaves out
- expr: the kit gate runs `go build ./...`, which fails on the untouched parent (Amendment 4)
- fastify: npm test with file names also runs its type tests, which fail on them
- fastmcp: its suite takes over 5 minutes in the box and fails there
- go-git: server and ssh tests fail in the box
- go-sdk: its own suite is flaky here (TestStreamableTransports)
- gosec: one test run takes over 5 minutes in the box
- griffe: a dev dependency installs from GitHub, which the locked box refuses
- isort: its suite clones projects from GitHub
- jwx: does not build with the Go version in the box
- kin-openapi: its suite downloads an API directory from the network
- litestar: a dev dependency installs from GitHub, which the locked box refuses
- llm: the stack's install reads a pinned dependency as a group name (kit bug)
- mcp-go: its suite takes far over 5 minutes in the box
- minify: the kit gate runs `go build ./...`, which fails on the untouched parent (Amendment 4)
- narwhals: the stack install asks for all extras, which this repo declares as conflicting
- nox: its suite needs a download the sandbox network refuses
- openai-agents-python: its suite takes over 5 minutes in the box and one test needs rclone
- pdm: its suite fails in the box
- pypdf: its tests need optional packages (Pillow) the stack install leaves out
- pytest: version comes from git tags, which the task's single-commit repo has none of
- python-sdk: a dev tool installs from GitHub, which the locked box refuses
- scrapy: its tests do not build in the box
- sh: a 5-second test fails under the gate race detector here
- task: one test run takes over 5 minutes in the box
- undici: its suite hangs in the box
- validate: its suite takes over 5 minutes in the box
- yq: tests fail in the box, which runs as root here

**Single commits:**

- a2a-python-7df11c4c: ticket: the suite starts servers and gives them 3 seconds: it failed the factory gate under load
- anyio-61d16c12: check: the real commit fails its own suite here
- axios-530adb0a: check: the real commit fails its own suite here
- bubbletea-59f574f7: ticket: The test compares exact terminal bytes and step labels with regenerated golden files that are not among the test files, so the agent would have to reproduce them
- chroma-fb8876c8: check: the real commit fails its own suite here (TestLongTokensMatch)
- cli-0683c24d: ticket: Existing table test pins the return value of the unexported serializedListElements, whose contract changes from unquoted text to raw JSON tokens (e.g. `"a"` with quotes); no issue could reasonably ask for that
- excelize-53f3ce29: check: the real commit fails its own suite here (TestZip64)
- expr-31438123: ticket: A compiler test pins the bytecode encoding of the cast (new constant vm.CastKind, OpCast argument CastKind+int(kind)); that is an implementation detail no issue would ask for, and stating it gives away the design
- expr-62e68c09: ticket: a test compares the disassembly with the name of a new internal opcode (OpCallBuiltinSafe) and its layout, which no issue about nesting depth and memory limits could reasonably ask for
- fastapi-2792134b: ticket: fails on the base only with one version of a dependency installed
- fastapi-e9e8f83c: ticket: Tests check object identity on private plumbing (get_dependant(...).dependencies[i].concurrency, Depends(...)._concurrency, get_semaphore(), private callable caches), so a correct behavioural fix with another design would fail
- go-sdk-53a75c60: ticket: the tests call the private validateRequestMeta with a changed signature
- goja-5e92a7e2: ticket: its tests compare about 35 parser messages with exact positions, too many for a ticket to state
- libopenapi-7b75050d: check: the real commit fails its own suite here (TestTaggedUnionEffect, TestUnionRetainsBothPolaritiesAfterReorder)
- logfire-4fb7fb7e: check: the real commit fails its own suite here
- mcp-go-737bf07f: ticket: The tests are in the server package and read the private inflightCancels map through the private inflightKey helper; a correct fix that reworks this tracking would not compile against them, and no issue could ask to keep those names
- oapi-codegen-c4e7f51d: check: the real commit fails its own suite here (TestRemoteExternalReference)
- ogen-637b3c1c: ticket: its test imports a package generated from a spec file that only the commit adds, under exact names
- ogen-8cb59733: run: its race suite runs past the time limits here, so the gate fails on the parent (Amendment 5)
- ogen-a3c866a3: ticket: its test uses endpoints generated from a spec that only the commit extends, under exact names
- sqlglot-0ca053a1: check: the patch touches a submodule and does not apply
- sqlglot-a9982280: ticket: the tests compare long generated SQL exactly: the ticket would have to hold the answer word for word
- sqlglot-fdcff8fa: check: the patch touches a submodule and does not apply
- sqlite-utils-3309bd44: ticket: wording only: the ticket would have to hold every message word for word
- starlette-5dc0b76d: ticket: A test swaps the file by monkeypatching os.open with a (path, flags) stub and comparing the path to the original Path object, so a correct fix that opens the file any other way (builtin open, an opener) fails; an issue could not ask for that
- strawberry-47320313: ticket: one test reads the init-timeout task through the test clients' debug handler: it needs a matching edit in tests/http/clients/base.py and a specific internal handler attribute, which no issue would ask for
- tox-467fb3ad: check: the real commit fails its own suite here
- typescript-sdk-c64fdd59: check: the real commit fails its own suite here
- uvicorn-68d85a7a: check: the hidden tests pass on the parent
- uvicorn-e6a0beef: ticket: Tests rely on internal plumbing: they poll server_state.lame_duck, replace the `random` name inside the HTTP/2 module with a stub that only has uniform(), and import new helpers from tests/utils.py, which is not a test file
- validator-181b2ba9: ticket: translation strings only: the ticket would have to hold the answer word for word
- validator-f8ba94e5: ticket: translation strings only: the ticket would have to hold the answer word for word
- werkzeug-e7090bf4: ticket: The commit removes the temp-file parameters of stream_encode_multipart and the encode_multipart helper, and its only test change is a deleted test; nothing checks new behaviour
- yq-fad8a66b: ticket: Tests pin about ten exact error messages, which check wins when several apply, many narrow accept/reject cases and a memory limit; a fair ticket would have to spell out the whole design, far beyond a normal issue
