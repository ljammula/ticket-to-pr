# Plan: Horthy's practices and Copilot across ticket-to-pr (2026-12-14)

Status: reviewed (Fable, adversarial, 12 findings), fixed, proven on the sandboxes. Released as `v2`; `v1` untouched.

## Outcome

By **2026-12-14 08:00**, Kanna can run his own Go and Python repos through ticket-to-pr with
Claude, Codex **or Copilot**. Every ticket is planned before code; risky plans wait for him in a
draft PR; each PR shows the ticket's outcome check and how complexity changed. This works on the
local runner and on GitHub Actions.

Measured later, not tonight: the planning stop rule (≥ 4 of the first 5 planned tickets merge with no
rework from a wrong approach, each plan ≤ 15 min to read, by **2026-12-22**). On a miss, planning
goes back to `plan: review` only, or comes out.

## What changes (scope)

| # | Change | Local runner | Actions |
|---|---|---|---|
| 1 | Plan before code: HumanLayer `rpi` (MIT, vendored at 4d69d20), unattended; `plan: auto\|review\|skip` per ticket; risky paths in `.ticket-to-pr/plan-paths` | built | to build |
| 2 | Risky plan → draft PR; comments revise it; `plan-approved` label builds it on the same PR | built | to build: plan job, plus a workflow on the label |
| 3 | "How we'll know it worked" in the ticket template, quoted in the PR body | built | to build |
| 4 | Ownership line in the build and plan prompts ("reuse or remove before adding") | built | to build |
| 5 | Complexity of changed files before → after (gocyclo, radon) and SlopCodeBench's heaviest ruff rules, in the PR body; reports, never fails | built | to build |
| 6 | PR touching a risky path with no reviewed plan opens with a "read the code" warning | built | to build |
| 7 | Rule of two (repeat mistake → lint rule, check or AGENTS.md rule, naming the PR) | INSTALL.md | same doc |
| 8 | Copilot CLI as an agent: fine-grained token with only Copilot Requests (classic/OAuth refused), no GitHub MCP, no repo hooks trusted, git commit/push and gh denied | written, untested in the box | to build |
| 9 | Release as a new tag `v2`; `v1` stays where it is, so swiftwren's series (to 12-15) does not change mid-run | — | tag |

Not in scope: Copilot's cloud agent (not on the free plan; another product), a host-side token
proxy like buildgate's (hardening before the core is proven), machine checks on plan content
(buildgate's checks grew their own defects).

## Smallest proof, per item, before 08:00

| Proof | Where | State |
|---|---|---|
| `plan: review` ticket → draft PR holding only `.agents/artifacts/<id>/` | Go sandbox, Codex | ✅ PR #21 (after a fix: repos gitignore `artifacts/`, now `git add -f`) |
| Comment on the plan → rerun → plan revised, one comment from the runner | Go sandbox | to do |
| `plan-approved` → rerun → code on the same PR, marked ready, body has outcome and complexity | Go sandbox | to do |
| `plan: auto`, no risky path → plan and code in one run | Python sandbox, Codex | running |
| Copilot: same three runs | both sandboxes | blocked: needs Kanna's fine-grained token (2 min, morning). Host CLI flags proven (`-p … --no-ask-user --disable-builtin-mcps` answers) |
| Actions: plan → draft PR → label → PR, on the sandbox, workflow at `@main` | Go sandbox | to do |
| shellcheck, actionlint, `bash -n`, `py_compile` | kit | ✅ for the local runner |

## Risks I know of

- The plan PR's feedback reaches an unattended agent: only OWNER/MEMBER/COLLABORATOR comments are
  passed, and the runner's own comments are skipped by a marker.
- Every ticket now runs one more agent session (about 3 min on a small ticket): cost in time and
  subscription quota.
- `rpi` was written for a person answering questions; unattended, its questions become
  "Design Questions" with a recommendation that is then built without review on `plan: auto`.
- A plan committed under `.agents/artifacts/` stays in the repo after merge (decisions near the
  code); repos that want them out must delete them by hand.
- Copilot free plan: limited monthly premium requests and model choice; a long ticket may run out.
- Actions planning needs a second trigger (label event); a label on any PR from a writer starts a
  paid Actions run.
- Editing a running bash script in place corrupts the run: edits now go to a new file and `mv`.

## Stop case first

This adds a phase and an agent to a kit that "passed" on 5 tickets three days ago, before swiftwren's
proof (12-15) is in. Arguments to stop or shrink: (a) Kanna's own rule "no hardening or polish until
the core beats the baseline" — planning is not hardening but is new scope he explicitly said yes to;
(b) the Actions half doubles the surface; doing local-only tonight and Actions after 12-15 is the
smaller bet; (c) Copilot cannot be proven without his token, so "ready by 8" for Copilot means
"ready to try", not "proven".

## Adversarial review (Fable, 2026-12-14 ~01:00) and what was done

| # | Finding | Done |
|---|---|---|
| 1 | A failed agent session could produce a ready PR with only the plan | Guard: a change to the plan alone is "no change". Proven: agent cut off after 5 s → NOT DONE, PR stays a plan |
| 2 | Agent box and `live.sh` (keys) shared the tool cache | `live.sh` uses its own volume `tp-live-cache` |
| 3 | Image tag not bumped: Copilot missing for existing installs | Tag `:2`; Copilot pinned `@1.0.125` on Actions |
| 4 | `github_pat_` prefix proves no scope; deny rules bypassable | `agent_check` asks GitHub and refuses a token that sees any private repo; Copilot deny rules removed |
| 5 | Missing plan file list → unreviewed build | Treated as risky |
| 6 | `set -e` off inside `work_ticket` | Explicit failure checks on fetch, checkout, commit, push, comment |
| 7 | Approved PR rebuilt on every rerun | Title `Plan: …` marks a plan; otherwise "ALREADY BUILT" |
| 8 | MEMBER/COLLABORATOR wider than "can write"; fork PRs | Writers only (permission API); same-repo PRs only |
| 9 | Comments during a run lost; old comments replayed on approval | A `seen=` marker records when comments were read; only later ones are passed |
| 10 | Plan dir added after the guard; unsafe ticket id; half plans | Staged inside the guard; id sanitised; an outline is required |
| 11 | Draft PRs on private Free repos; no trap; `.agents` not protected | Draft falls back to a normal `Plan: …` PR; the others are noted, not changed |
| 12 | Complexity ignored deletions; radon on 3.11 | Deletions count; radon on Python 3.13 |

Not taken: "default `plan: skip`" (Kanna asked for every ticket to plan; the 12-22 stop rule tests it)
and "defer all Actions work" (taken in part: planning stays local; Copilot, ownership, outcome and
complexity went to Actions, which add no new trigger or token).

## Proofs (2026-12-14)

| Proof | Result |
|---|---|
| Plan → draft PR → comment → revised → waiting → approve → code on the same PR (Go, Codex) | PR #21 (before the fixes) and PR #22 (after) |
| `plan: auto`, no risky path → plan + code in one run (Python, Codex) | 4 min, outcome and complexity in the body |
| Copilot in the box (Python, `plan: skip`, fine-grained token) | 2 min, gate passed, 0.92 AI credits, box home empty afterwards |
| Actions `v2` with Codex: outcome + complexity in the PR body | sandbox PR #23 |
| Copilot on Actions | see the release notes |
