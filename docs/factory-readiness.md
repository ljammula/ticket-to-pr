# Can ticket-to-pr run unattended?

**Verdict — use it for supervised draft PRs. Hold unattended queue operation.** A maintainer who knows the repo can get real work merged and ask for revisions without leaving the PR. The weak point is knowing when to walk away. An operator can see a successful result with inconclusive tests, lose sight of work after a failed start, or spend another build figuring out whether to retry. Fix those before adding more autonomy.

This review treats “lights-on” as accepting a ready ticket, running within limits, and leaving either a verified draft or a durable, actionable exception, even after a restart. A person still owns approval and merge. Deployment and production recovery are outside the kit's remit.

Reviewed 2026-12-23 at `bdfb091`. The evidence covers the Mac runner, retained local records, GitHub PR outcomes and checked-in evaluations. Actions was reviewed in source only. No fresh paid builds or novice usability study were run.

## Fixes on main after the review

[PR #197](https://github.com/ljammula/ticket-to-pr/pull/197) isolates hook Git variables.
[PR #201](https://github.com/ljammula/ticket-to-pr/pull/201) adds durable local history, stricter test evidence,
local publisher locking and draft recovery. All three [CI jobs](https://github.com/ljammula/ticket-to-pr/actions/runs/51482521765) passed.
The findings below describe the original snapshot. The remaining rollout risks include cross-machine races,
manual saved-plan reconciliation, operating limits and the proposed pilot. The default evidence policy still warns.
Use `TP_RED_ON_BASE=block` where inconclusive evidence should stop publication.

## What actually shipped

| Question | Observed | What it tells us |
|---|---|---|
| Did the drafts go anywhere? | 46 of 48 distinct PRs merged, two closed unmerged. | Strong evidence of usefulness under supervision. The denominator starts at publication. |
| How often did work come back? | 21 PRs had one successful linked run, 27 had two to five. Of the 46 merges, 25 had repeat runs. | Budget for a second interaction. A revision can reflect changed scope, a conflict or a defect. |
| Where did time go? | 48 initial runs took 14.2 aggregate hours, 51 apparent revisions took 10.6 hours. Median durations were 12.2 and 9.5 minutes respectively. | Revisiting drafts consumed 43% of recorded successful run time. These are summed durations, excluding human wait and failed runs. |
| Did a green first attempt end the work? | 95 of 99 successful PR-linked runs recorded first_attempt=pass. | This counts attempts inside a run. It cannot measure first-draft acceptance. |
| What stopped work? | Six not-done records included three infrastructure failures after 43, 16 and 4 minutes, one gate failure and two protected-path plans. | Operators need different next steps for infrastructure, code and policy failures. |

**How to reproduce the snapshot.** Under `~/.cache/ticket-to-pr/runs/`, 552 dated folders held 179 top-level result.tsv files and 121 status.tsv files. The status records span Dec 22–23 and eight checkout names, including sandboxes. Join by run folder. Of 104 done records, five had no URL. Group the other 99 by exact URL and match against GitHub PR state using `gh pr list --state all` per repo. Each URL had one run without feedback.md. The other 51 had both feedback.md and comment.md, used here as a revision proxy. Sum result.tsv seconds by group. The cache is mutable and samples multiple kit versions. Two status records lacked a final state at capture. Missing records, preflight exits and pruning prevent a reliable submitted-to-merged rate. Merge data says nothing about subsequent regressions or reviewer minutes.

## Where the operator feels friction

| Stage | Keep | Change |
|---|---|---|
| First install | [One-command setup](../README.md#install), doctor, gate-only and a local kit that avoids repo churn | The operator still has to decide whether the gate is representative, configure sign-in, check draft CI and pick a ticket template path. Give one guided smoke run that prints the exact template, base, checks and remaining actions for this checkout. |
| Start | Short ticket IDs, explicit plan approval, effective settings with sources | Show the decision before spending tokens. Preview plan mode, protected paths already declared, test discovery, review availability, maximum attempts and where the draft will land. |
| Monitor | [Status](../local/README.md#status) gives elapsed time, logs, plans and PR conflicts across repos | Give each accepted ticket an owner, last progress time, reason and one safe next command. Distinguish CI waiting, skipped, absent, failed and passed. |
| Review | Draft by default, guarded commit, warnings, same-PR [revision](../local/README.md#revise-a-pr) | Lead with each acceptance criterion, evidence, unresolved risk and what changed since the last review. Keep logs in details. Ask reviewers why a revision was needed. |

## Gaps in order of consequence

### P0 — Protect the developer's checkout

[Go base_tree](../stacks/go/check.sh#L157) clones the base and checks it out with git -C. With a linked worktree's absolute GIT_DIR inherited from a hook, that checkout can target the developer's own HEAD. In a disposable two-commit repo I ran the current function with mirroring stubbed and GIT_DIR exported. Git status changed from a clean trial branch to detached HEAD with a modified file. This isolates the checkout step. [T-129](../backlog/T-129-hook-in-a-worktree.md) already tracks the full push scenario.

**Close when** real local pushes from main and linked worktrees preserve branch, HEAD, index and file contents on pass and failure, and the comparison tree contains the expected base. Test every installed hook that switches repos. Verify update reaches existing unedited gates and flags edited copies.

### P0 — Make the evidence match the verdict

Among the 48 initial runs, only three recorded a changed test failing on base. Another 21 recorded a new API dependency, 15 found no recognized test, five were unknown and four passed on base. These are different kinds of evidence. A missing symbol alone cannot establish correct behavior.

Two concrete failures matter most.

- All five unknowns were recorded as pass. [red_verdict](../local/lib/redbase.sh#L534) accepts unknown even in block mode. The PR warns, but a consumer reading [result.tsv](../local/run.sh#L1175) can miss the distinction.
- All 15 initial kit PRs reported none, yet all 15 squash commits changed shell files under tests/. [Test discovery](../local/lib/guard.sh#L722) misses this repo's shell suites. [The PR warning](../local/lib/redbase.sh#L542) says no test file changed. Repeated inaccurate warnings teach reviewers to ignore the next one.

**Close when** the CLI, record and PR distinguish gate success from behavioral proof. Report unsupported suites explicitly, allow a trusted repo-defined test mapping, and require a named human exception for inconclusive bug evidence before promotion. Cover shell tests, skipped tests, new symbols and environment errors with fixtures. Keep documentation-only work exempt. Turning on block globally today would penalize this kit and still accept unknowns.

### P0 — Account for every accepted ticket and recover safely

[Batch execution](../local/run.sh#L1716) checks the base before starting individual records. [Base resolution and clone failures](../local/run.sh#L740) can remove a record just written. A batch with only waiting plans can exit successfully. [Status](../local/lib/status.sh#L127) keeps the latest record per ticket path and clean/prune remove history. In an isolated CLI fixture a later done run without a URL hid an earlier gate failure. This is useful for a current inbox but insufficient for incident reconstruction.

[Publishing](../local/run.sh#L1267) pushes before creating a PR. A GitHub interruption between those steps leaves a branch. A fresh build uses a timestamped branch. Operators need to know whether to finish publishing or rebuild.

**Close when** a small durable record exists before preflight, survives cleanup and links attempts to repo, ticket, base, policy, tested commit and PR. Expose structured status and explicit waiting states. On retry, reconcile the remote branch and PR against the tested commit. Test duplicate submissions, a failed base gate, process death after push, a lost PR response and pruning. Each must yield one accountable outcome and at most one active build PR per ticket. Reuse GitHub for PR state.

### P1 — Bound unattended work and route exceptions

[Per-step timeouts](../local/README.md#settings), cost records and infrastructure classification already exist. A ticket can still multiply sessions through retries, review fixes and best-of-N. A person must poll the local inbox. [Actions](../.github/workflows/ticket.yml) has job timeouts and concurrency, but the Mac inbox reads local files.

**Close when** a repo can cap concurrent work, total elapsed time and sessions across attempts, pause intake, and route stale or blocked tickets to an owner once. Treat missing price data as unknown. Demonstrate a hung agent, expired sign-in and unavailable GitHub without a retry storm. Start with a scheduled status check and existing CI notifications.

### P1 — Prove what improves quality per reviewer hour

None of the 99 linked successes had a review field. This gives no evidence of cross-model review effectiveness on those PRs. The [planted cases](../eval/review/results-2026-12-19.txt) show both reviewers stopped 5/5 plants, with one false stop and one error for Codex and neither for Sonnet. Five clean cases per reviewer are too few to set a universal default. The [six-task comparison](../eval/README.md#what-the-first-run-6-tasks-dec-16-2026-did-and-did-not-measure) also documents reruns and flaky tests.

**Close when** a prospective pilot records every submission, first-draft acceptance, revision reason, active reviewer minutes, elapsed time, spend coverage and linked reverts or fixes within 14 days. Compare similar tickets by repo and size with and without extra review. Keep failed starts in the denominator. Enable extra review where the reduction in escaped defects or reviewer work warrants the time.

## Decision for the next rollout

1. **Today** keep human review and draft CI isolation. Check doctor warnings before onboarding. Avoid relying on the affected linked-worktree hook until T-129 passes. Inspect unknown and none results manually.
2. **After P0** run a supervised pilot of 50 consecutive real submissions across at least two repos. Include a new maintainer doing setup from the README. Track time to first verified draft and every step requiring outside help.
3. **Before unattended intake** require all 50 submissions accounted for, zero altered checkouts or duplicate PRs, every inconclusive bug explicitly routed, and every injected interruption recovered or surfaced within 15 minutes. Require working limits and pause controls. Compare reviewer time and follow-up defects with the team's existing workflow before expanding.

These are proposed pilot thresholds. A clean pilot earns a limited rollout with monitoring. It cannot establish a rare-defect rate or justify automatic merge.
