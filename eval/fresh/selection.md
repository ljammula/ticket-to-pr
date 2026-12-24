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
