# Hard multi-file set (hard2): how tickets are picked
Written 2026-12-17 ~19:20 UTC, before any candidate was listed. Applied mechanically.

Repos, in this order per stack (popular, public, tests run offline in under 10 minutes, none used in the Dec 17 hard set):
- Go: spf13/cobra, urfave/cli, go-playground/validator, alecthomas/kong, BurntSushi/toml, gorilla/mux
- Python: marshmallow-code/marshmallow, python-attrs/attrs, pallets/click, jazzband/tablib, Textualize/rich
- Node: unjs/c12, unjs/citty, unjs/unstorage, unjs/defu, unjs/pathe

Quotas: Go 3, Python 3, Node 2 (8 tasks). At most 1 task per repo; take repos in the order above until the quota fills.

A commit qualifies when ALL hold:
1. eval/mine.py --hard --since 2026-01-01 lists it (non-merge, 3-20 files, 60-800 changed lines, code and tests together, no dependency files, source in >=2 dirs or >=3 files).
2. Stricter than mine.py: >=3 non-test source files changed AND >=120 changed lines in non-test source.
3. cross=yes (an unchanged test file uses a changed source module, so a narrow fix can break tests the ticket never names).
Within a repo, take the newest qualifying commit.

Mechanical skips (each logged with its reason): validate.sh fails (gold tests do not fail on base 3/3, or gold does not pass 3/3, or stock gate cannot run on base); the hidden tests only call private names (no issue could ask for them); tests need network or external services; the suite takes over 10 minutes.

Tickets: written by hand from the gold diff before any arm runs: behaviour, public names and signatures the hidden tests call, acceptance criteria; no code, no test names. Both arms get the same ticket.
Arms: factory (local/run.sh --agent external, current main 75eb57a + this eval) and bare (eval/bare.sh), same model (Opus 5.5 subagents), same brief apart from how each arm builds and finishes. 3 trials per arm per task.
Margin fixed before the run: non-inferiority margin 10 points (compare.py --margin 0.10); with n=8 a tie cannot prove it, so the decision reads the paired results, not the interval.

## Amendment 1 (written after the first mining, before any ticket was written or any arm ran)
The first repo list filled Go 2 (validator, kong), Python 2 (click, rich), Node 0; gorilla/mux would not clone (shallow history error), jazzband/tablib, marshmallow, cobra, defu had no candidate since 2026-01-01.
Extend each stack with these repos, in this order, same rule, same quotas, still 1 task per repo:
- Go: gin-gonic/gin, labstack/echo, go-chi/chi
- Python: fastapi/typer, encode/starlette, hynek/structlog
- Node: honojs/hono, unjs/h3, colinhacks/zod
If a stack still does not fill, it runs short; no further relaxation.

## Skips logged during validation (mechanical, per the rules above)
- echo-59aacddc: gold commit fails its own tests here (server tests through the box proxy) -> echo-1855061e.
- echo-1855061e: gold fails its own tests here (same cause) -> echo-af07b69b.
- click-4b302e62: hidden tests pass on the base already (not fail-to-pass) -> click-7a81527c.
- rich-f924a21a: base and gold suites can't run in the sandbox (test deps not installed by the stack's install: `attr` missing); same for any rich commit -> next Python repo: starlette-38f8999a.
- hono-6cbe361b: base and gold full suites fail in the sandbox (a test fetches the network; published-declaration build tests); same for any hono commit -> next Node repo: zod-4690a905.
- h3: h3-ce221eac validated, so h3-98e6de0d (prepared as a fallback) is not used.
- typer-829576c5: hidden tests pass on the base (not fail-to-pass); typer has no other qualifying commit; structlog has none -> Python runs with 2.
- zod-4690a905: the stack's install can't run (packageManager `nub@0.8.3` unsupported); same for any zod commit -> no Node repo left; Node runs with 1.
- echo-af07b69b: gold fails its own tests here (server tests, same cause as above); same for any echo commit; chi and gin have no qualifying commit -> Go runs with 2.

## Final set (5 tasks; short per the rule, not relaxed)
kong-d6ade55d, validator-b599053e (Go); click-7a81527c, starlette-38f8999a (Python); h3-ce221eac (Node).
