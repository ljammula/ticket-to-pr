# Measuring the reviewer

How well does the cross-model review (`TP_REVIEW_AGENT`, `local/lib/review.sh`) find what matters? Two sets:

| Set | What | Run |
|---|---|---|
| Planted | five merged public commits, each clean and with one planted problem (`plants/`) | `run.sh`; results in `results-2026-12-19.txt` |
| Real misses | four PRs this kit opened that a person or a later review had to fix, each before and after that fix | below |

## Real misses (Dec 22 2026)

Of 50 merged PRs this kit had opened on four repos, by the PRs' own commits, 45 merged as the agent left them or with only a merge from
`main`, and one dropped a leftover notes file. The other four needed a fix to the change itself:

| Case | What was wrong | Repo |
|---|---|---|
| stale state | a read recomputed a stored record from the current state, so it failed once that state changed | private |
| missing refusal | an empty reference was accepted and would share one idempotency key | private |
| double status | a helper wrote the HTTP status and its callers wrote it again; the tests passed | todo-kafka-service #52 |
| repo rule | a test swapped a package variable, which the repo's standards forbid | todo-kafka-service #66 |

Each arm reviewed all eight changes (before and after) twice, through the runner's own review step. The "missing
refusal" change also held a real hole its fix did not close (refunds capped by the authorized amount, not the captured
one; closed later by a database constraint), so it counts apart: it was there in four reviews per arm.

| Reviewer | Misses found (of 8) | The hole: reported / blocked (of 4) | Blocked for anything else | Tokens a review |
|---|---|---|---|---|
| Codex `gpt-6-luna`, as shipped | 1 | 4 / 4 | 0 | 103K |
| the same, given the repo's rules, correctness first | 1 | 3 / 3 | 1 | 136K |
| the same as shipped, high reasoning effort | 0 | 0 / 0 | 0 | 148K |
| rules and high effort | 1 | 0 / 0 | 6 | 188K |
| Claude Sonnet 5.5, as shipped | 4 | 3 / 0 | 0 | 142K ($0.10) |

What follows from it:

- **The prompt and the effort were not the limit; the model was.** Neither the repo's rules nor more reasoning helped
  `gpt-6-luna`, so neither was merged. With both, it stopped tickets for the runner's own `backlog/` edit.
- **The two models find different things.** Sonnet found the stale state and the double status both times, and never
  blocked. `gpt-6-luna` blocked on the money hole every time, and missed most of the rest.
- **No arm** found the missing refusal, and one review of the 10 that could found the broken repo rule. A rule like that belongs
  in the repo's gate, as a lint check.
- **Small numbers:** four cases, two trials, judged by reading each finding. Enough to drop an idea, not to rank models.

Two of the 32 high-effort and rules-with-high-effort reviews were lost: the reviewer quoted code in its JSON without
escaping it. The prompt now has it check its file with `jq`; on the case that lost both, 8 of 8 reviews then parsed.
