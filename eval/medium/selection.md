# Easy/medium set (medium1): how tickets are picked
Written 2026-12-20, before any candidate was listed. Applied mechanically.

Purpose: can local Qwen4-35B-A3B take the small tickets (2-5 files) that would be handed to it, against Haiku 5.5. The hard set (kong, validator, click, starlette, h3) is not reused: no repo or commit from it.

## Source A: public third-party repos, in this order per stack
- Go: spf13/cobra, urfave/cli, BurntSushi/toml
- Python: marshmallow-code/marshmallow, python-attrs/attrs, hynek/structlog
- Node: unjs/pathe, unjs/citty
Quotas: Go 3, Python 3, Node 1. At most 1 task per repo. Take repos in the order above until the quota fills; within a repo take the newest qualifying commit.

## Source B: my own todo-kafka-service (public)
Its 5 mined commits (T-001, T-004, T-005, T-006, T-007), judged by the same commit rule as A. No quota beyond the 5.

## A commit qualifies when ALL hold
1. eval/mine.py (default, not --hard; --since 2.years) lists it: non-merge, code and tests together, no dependency files, not docs/CI-only, not a bump.
2. Tightened: 2-5 files changed AND 40-200 changed lines (mine.py's own numstat).
3. Its tests run offline (no network, no external services) and the stock gate's suite takes under 10 minutes.

## Mechanical skips (each logged with its reason)
- eval/validate.sh fails: gold does not fail on base 3/3, or does not pass 3/3, or the stock gate cannot run on base.
- Flaky or timing-dependent hidden tests.
- Hidden tests only call private names (no issue could ask for them).
- The stack's install fails in the sandbox (Node has failed before: zod, hono). A repo that fails this is skipped for every commit.
- A commit outside rule 2 is skipped, whatever its source (for B too: a T-commit over 5 files or 200 lines is skipped, not trimmed).
- If a stack's quota does not fill, it runs short; no relaxation.

## Not used
ticket-to-pr, pi-harness, todo-service (mine.py found 0 candidates); agent-configs (2, both over the size rule).

## Tickets and arms (fixed before any run)
- Tickets written by hand from the gold diff: behaviour and the public names/signatures the hidden tests call; no code, no test names. Same ticket for both arms.
- Claude plans each ticket once (plan: review); both arms reuse that plan.
- Same reviewer for both arms: TP_REVIEW_AGENT=codex TP_REVIEW_MODEL=gpt-6-luna.
- Arms: Qwen4-35B-A3B via pi, Haiku 5.5 via claude; one trial each, one ticket at a time.
- Scored on the commit's hidden tests (eval/score.sh). A review block scores as a fail; both numbers are reported.
- Pass bar: not set. The user sets it before the first run.

## Skips logged during validation (mechanical, per the rules above)
- attrs-c9efbf15: gold fails its own tests here (base and gold fail/fail 3 of 3) -> next newest attrs commit attrs-5aa76a44.
- attrs-5aa76a44: hidden tests build-fail on base and pass on gold 3 of 3, but the full suite fails on gold (4 failures that need a different environment: pyright baseline, `dev1` version parse, one converters test) -> not fail-to-pass by validate.sh; attrs has no further pick (1 task per repo) -> Python runs with 2.
- pathe-14928279: gold fails its own tests here (`pnpm test` includes a format check that fails on the sandbox's `.pnpm-store`; hidden and full both fail) -> citty.
- citty-f40f1a25: same cause as pathe; no Node repo left -> Node runs with 0.
- todo-kafka-service: T-001 (276 lines), T-004, T-005 (6 files), T-006 (7 files) are over the size rule; only T-007 (d1e86487) qualifies.

## Final set (6 tasks; short of the 10-12 target per the rule, not relaxed)
cobra-ad460ea8, cli-12b8bd94, toml-6a671b23 (Go); marshmallow-f07eadc8, structlog-0eef50d9 (Python); todo-d1e86487 (Go, own repo).

## Decisions (2026-12-20, user: "Select for me"; written before any arm ran)
- Set: the 6 validated tasks, no relaxation (attrs-5aa76a44 and Node stay skipped).
- Pass bar (chosen by Claude on the user's delegation; the user may overturn it before the first run): the primary number is hidden-test passes out of 6 with a review block counted as a fail. Qwen4 passes the bar when it is within 1 of Haiku 5.5 (Qwen4 >= Haiku - 1) AND passes at least 4 of 6. Minutes, tokens and spend are reported, not part of the bar. With n=6 a tie proves nothing; the paired table is the result.
