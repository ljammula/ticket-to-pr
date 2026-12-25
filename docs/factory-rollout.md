# From supervised tickets to unattended draft PRs

**Proposed decision for [#253](https://github.com/ljammula/ticket-to-pr/issues/253)**

> **Status, 2026-12-25: kept as a record of the proposal.** Steps 1 and 2 are merged, each in a smaller form than
> below. Step 1 ([#266](https://github.com/ljammula/ticket-to-pr/pull/266)): the same named test must fail before the change and
> pass after it, a warning by default. Step 2 ([#264](https://github.com/ljammula/ticket-to-pr/pull/264)): the push check judges the
> commit, not uncommitted changes; it still judges only the checked-out branch.
> Steps 3 to 6 are on hold and are not planned work. Revisit steps 3 to 5 when a second machine queues work. Intake stays supervised.

Keep intake supervised until the pilot below passes. Then allow one bounded queue to produce drafts in the pilot repos. A maintainer still decides whether to approve a plan, run privileged CI, mark a draft ready and merge. Pause existing automation before enrolling a repo if it can bypass those decisions.

The [readiness review](factory-readiness.md) explains why a merge rate alone cannot answer this question. This plan proposes six independently reviewable changes. Start steps 1–3 in parallel. Run step 3 before enabling new policies. Steps 4 and 5 share the same ownership and budget records. Complete all five before the pilot.

```text
submission -> durable receipt -> owner acquired -> build within limits
                                      |                    |
                                      |              gate + test evidence
                                      |                    |
                                      +--- exception <-----+----> verified draft
                                               |                         |
                                         named operator              reviewer
```

## Delivery order

### 1. Prove the bug fix

**Runner maintainer** · [test selection](../local/lib/redbase.sh), [ranking](../local/lib/bestof.py), [gate cases](../tests/gates.sh)

- Use the existing base repository's `.ticket-to-pr/test-cmd` first. Add a small adapter for the kit's shell suites. Run the changed test on both trees with identical inputs. Require a named assertion that fails on base and passes on the candidate. A missing command, syntax error, unrelated failure, timeout or absent result is inconclusive. Validate against the original ticket and the tested tree even after a review fix or best-of selection.
- Use a trusted harness to match the test ID and assertion across runs. Ignore markers printed by candidate code. Treat duplicate, skipped or missing results as inconclusive. If the harness cannot establish the cause, route to review.
- Start in observation mode. Before unattended intake, enforce blocking for bugs and features in the pilot. Pin ticket type and policy at intake. Reject attempts to relabel a bug or turn blocking off. Keep the feature allowance for a new API separate from bug proof. Show gate outcome, evidence, skipped files and tested commit together in history and the PR. Route exceptions to a named reviewer with a reason. A waiver leaves the automated path and never counts as verified.
- **Exit** by replaying a real shell regression and a passing-on-both control alongside Go, Python and Node fixtures. Exercise missing runners, mixed suites, skipped tests, a missing API, a misleading failure marker, a policy downgrade and an unrelated failure. Block inconclusive bugs and features on every enabled path. Only a feature may use a confirmed missing API on base with a passing candidate test. Keep Actions supervised until its gate enforces the same decision.

### 2. Check the commit being pushed

**Installer maintainer** · [#232](https://github.com/ljammula/ticket-to-pr/issues/232), [hook](../install.sh), [gate](../local/run.sh)

For manual pushes, the hook reads the pushed refs but the runner builds a tree from working files. A local repair can mask a broken commit. Give hook mode the object IDs from Git's input. Check each distinct commit in isolation against the intended base. Keep interactive `--gate-only` useful for uncommitted edits. Handle deletions without a gate, peel tags and refuse unsupported objects or missing evidence in strict mode.

- Require the box in strict mode. The direct fallback must never run a side branch's scripts on the host. Resolve the default branch via a fully qualified remote ref and pin its merge base with each pushed commit. Block on an unknown base in strict mode. Keep the original checkout, index and ignored files untouched. Report the checked SHA and base. Detect outdated hooks in doctor and offer a safe update for unedited kit hooks. Preserve custom hooks.
- **Exit** with real local pushes from main and linked worktrees. Reject a broken commit with an uncommitted repair, accept a good commit with broken local edits, and reject a multi-ref push with one bad side branch. Include a tag named `origin/main` and an empty default branch name. Check the actual diagnostic, remote refs and local file contents. A missing runner must never silently downgrade strict mode.

### 3. Account for every submission and measure the baseline

**Operator and reviewer** · [status](../local/lib/status.sh), [spend](../local/lib/spend.sh), [revision](../local/lib/revise.sh)

Give each intake request a durable ID before preflight. Record rejected inputs separately. Link attempts, plan approvals, retries, revisions and publication recovery to the accepted ticket. Capture repo identity, ticket version, kit revision, effective policy, base and tested SHA, elapsed time, sessions, reported cost and PR outcome. Keep a minimal record through cleanup. Never collect prompts, credentials or source in the shared report.

- Record every transition with time and owner. Distinguish queued, active, awaiting approval, blocked, interrupted, published and settled. Reconcile with GitHub after restart. Keep unknown costs unknown.
- **Exit** when a failed sign-in, red base, killed batch, interrupted push and pruning each leave every submitted ID traceable. Recompute the same totals after a restart. Capture the supervised comparison cohort before changing policy.

### 4. Coordinate ownership across runners

**Runner and Actions maintainers** · [local publishing](../local/lib/publish.sh), [workflow](../.github/workflows/ticket.yml)

The [claim script](../scripts/claim/claim.sh) coordinates contributors to this repo. Installed kits need a shared authority. Use a trusted dispatcher to acquire ownership atomically before any paid work. Key it by canonical repository and stable ticket or issue ID. Store the ticket version separately so edits, aliases and retitled files cannot start competing builds.

- Send all enrolled writes through one trusted publisher. Cover new builds, plans, best-of, revisions including `--revise-all`, recovery and Actions. Disable any route that cannot comply. Only the publisher holds GitHub write credentials. Use an expiring lease with a generation number, renewal and an audited takeover. Serialize ownership transfer and publication at the same trusted authority. Reject stale writes after a takeover. Reconcile the branch, tested SHA, PR and saved plan before retrying. A network partition pauses new work and publication.
- [Runner pushes](../local/run.sh) bypass hooks. Assemble the final tree first, including the saved plan and the runner's `ready` to `in-review` ticket edit. Validate those edits separately from agent changes and run the gate on the final tree. Check the committed tree against the guarded and tested tree before push and verify the remote head against that commit after push.
- Reject ready overrides such as `TP_PR_READY=1`. Confirm draft state before revising. Never restore ready automatically on a lost response. Require privileged CI to check human approval of the exact SHA it runs. Test a maintainer marking a draft ready between the draft check and revision push. CI must refuse the new SHA until separately approved.
- Store recovery material privately before push, including the commit, PR body, their digests and the approval record. A replacement must recover without the original disk. Revalidate ticket, policy, approval and expected remote head. Stop for human review on drift or uncertainty.
- **Exit** when two machines and Actions race for one ticket and only one build starts. Kill the holder before push and after push, lose the PR response, then resume the old worker after takeover. Repeat with the first disk unavailable, a revoked approval, a changed tree and a lost revision response. Require no privileged CI, at most one active draft, no stale update, no duplicate paid retry for an already pushed commit and a visible exception on ambiguity.

### 5. Bound work and route exceptions

**Operator** · [resource scheduling](../local/lib/room.py), [settings](../local/lib/config.sh), [status](../local/lib/status.sh)

Before intake, set repo concurrency, cumulative elapsed and session limits, a named primary and backup, and a pause switch. Reserve capacity before launching parallel attempts. Enforce deadlines locally even during a partition. Hold reservations and block replacement builds until the previous worker is confirmed stopped. Include planning, review, fixes, best-of, recovery and scheduled revisions in the same ledger. Per-attempt timeouts and revision caps remain useful within it. If a dollar cap is required, admit only work whose maximum charge can be reserved.

- Pause stops new starts and publication. Let safe cleanup finish. Preserve work and claim state. Show the reason, last progress, owner and safe next action in one inbox. Notify once per incident, retry delivery with deduplication and escalate unacknowledged incidents to the backup.
- **Exit** by injecting a hung agent, exhausted capacity, unavailable GitHub, expired login and failed notification delivery. Require zero launches beyond limits, a visible exception within 15 minutes and safe restart without repeated notifications or lost claims.

### 6. Decide whether to expand

**Pilot lead** · Proposed thresholds to agree before collecting results

Use 50 consecutive eligible submissions under fixed, published criteria across at least two repos, including a shell suite and a supported application stack. Keep a human supervising throughout. Have a new maintainer install from the README and record time to first verified draft and every intervention. Compare with 50 supervised submissions under the same eligibility rules, matched by repo, type and size. Collect a prospective baseline if records are missing. Include eligible rejections and failed starts in both cohorts. Audit rejections against the same criteria. Keep drills separate from real work.

| Measure | Proposed decision rule |
|---|---|
| Accountability | 50/50 have a verified draft or an owned exception. Report rejected submissions and waiting plans separately. Waiting work keeps the decision open. |
| Safety | Zero altered checkouts, duplicate drafts, stale writes, limit breaches or unverified automated bug or feature publications. Every injected incident reaches an owner within 15 minutes. |
| Delivery | Verified drafts per eligible submission and first drafts accepted without code revision per published ticket must each meet the baseline. Record scope changes separately. |
| Human effort and cost | Mean active reviewer minutes per eligible submission must not rise. Report total spend divided by accepted drafts, price coverage and elapsed time through review. Set a spend cap before the pilot. Exceeding it or missing required cost data blocks expansion. |
| Quality after merge | Track linked fixes and reverts per merge for 14 days. Require no severe escape and no increase over baseline. Missing follow-up keeps the decision open. |

Missing denominators or incomplete baseline evidence keep the decision open. Stop intake and publication immediately on a safety breach. Preserve the evidence, reconcile active claims and return to supervised dispatch. Test pause and restart during a partition. Only the pilot lead may resume after reconciliation, a regression case and a successful repeat of the failed drill. Start a fresh cohort after a safety failure. Record the failure in the pilot report. A pass authorizes only the enrolled repos and limits. Reassess after the next 50 tickets. A small sample cannot establish a rare failure rate.
