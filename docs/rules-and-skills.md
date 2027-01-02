# Rules and skills for your repo

Teach every future ticket something about your repo: a **skill** says how to do a kind of work, a **rule** is one line
that stops a mistake from coming back. `ticket-to-pr --learn` suggests rules from your merged PRs.

## The repo's own skills

A skill is a folder with a `SKILL.md`: its front matter says what it is for, the rest how to do it. A repo keeps its own in
`.agents/skills/<name>/SKILL.md`, where the kit's `tdd` and `before-done` are too, and `install.sh` makes `.claude/skills` a link
to it. Skills still in `.claude/skills` work, and either folder may be a link to the other. Agents differ in
what they find by themselves, so the prompt for planning, builds, retries, review fixes and PR revisions lists the rest:

| Agent | Lists by itself | Told by the runner |
|---|---|---|
| `claude` | `.claude/skills` | `.agents/skills`, unless `.claude/skills` is a committed link to it |
| `copilot` | both | one whose unquoted description holds `: `, which it skips |
| `opencode` | both | one without a `name`, which it skips |
| `codex` | `.agents/skills`, without descriptions | both |
| `pi`, `external` | none | both |

The list gives each skill's name, description and path, read from the base commit (`local/lib/skills.py`). It is at most
8,000 bytes: the skills past that are left out and named in the terminal and on the PR, as is one that is not UTF-8 text, has
an odd name, or is a link to a place outside `.agents/` and `.claude/`. Some agents follow such a link by themselves, and the
guard does not cover what it leads to, so keep the files in the folder. A skill in both folders is listed once, from
`.agents/skills`; `claude` reads its copy in `.claude/skills`, so don't keep two that differ. A skill with `disable-model-invocation: true` is not listed, nor are the kit's own `tdd` and `before-done`, which
the prompt names itself. The reviewer and the test writer (`TP_TESTS_FIRST`) get no list. `ticket.yml` gives the same list on
Actions. The guard refuses any change under the root `.agents/` but to the run's own plan folder, and names one under a nested
`.agents/` on the PR. `bash tests/agents-live.sh` shows, with a stand-in for the model, what each agent at its pinned version
is told.

## Lessons from reviews

To keep a correction for every future ticket, write it as a rule and merge it. One `- ` item a line, one or two sentences, with the PR that taught it:

| File | Who gets it | Example |
|---|---|---|
| `.agents/rules/<topic>.md` | builder and reviewer | `- Return 400 for a malformed cursor. (from PR 41)` |
| `REVIEW.md` at the root | reviewer only | `- Rate a missing timeout on an external call as high. (from PR 52)` |
| `rules.md` at the root | builder and reviewer | the older place, still read |

- **Topics** are yours to name, such as `database.md`, in letters, digits, `.`, `_` and `-`. Only `.md` files directly in `.agents/rules/` are read, in name order.
- **Size:** 8,000 bytes for all the rules together, and 8,000 for `REVIEW.md`. What does not fit is left out, and a warning on the terminal and the PR names it.
- **When:** the builder gets them for plans, builds, retries, fixes and revisions; the reviewer for every review. They are read from the base
  commit. The session that writes tests first (`TP_TESTS_FIRST`) gets none.
- **On Actions** `ticket.yml` and `review.yml` use them too. `@claude` (`fix.yml`) finds them only through the line in `AGENTS.md`.
- **They only add.** A rule cannot weaken the guard, the gate or the review. A ticket cannot change these files.
- **A file it cannot read** (a link, a folder, not UTF-8) stops the ticket, and so does `.agents` or `.agents/rules` as a link to a folder with rules.
- **Moving from `rules.md`:** `git mv rules.md .agents/rules/general.md`. Agents do not read `.agents/rules/` by themselves; it is the kit's own place.

Not the same: `TP_MEMORY` records failed checks on one machine, and the `REVIEW.md` in a plan's folder lists that plan's next steps.

## Propose rules from merged PRs

```bash
ticket-to-pr --learn --no-pr     # preview: print and save the proposals, write nothing to GitHub
ticket-to-pr --learn             # open a draft PR with them
ticket-to-pr --learn --full      # read the last 300 merges again, for late comments and missed lessons
```

It reads the comments on your merged PRs and proposes up to three new rules and two removals. Read the draft, delete what you don't want, and merge. To keep a
rule it wants to remove, put its line back first. Your checkout is never changed.

**What it reads**

- It starts only when there are new merges since the last closed or merged rules PR. Then it rereads the 300 newest merges. If a rules PR is already open, it
  prints the link and stops. A preview does not count as a run.
- Comments and reviews by people who can write to the repo, and the parts of PR descriptions that tell of a fault found or fixed. What an agent writes from a
  person's account counts as that person's.
- Not bots, the runner's own replies, the descriptions of ticket PRs, or PRs that add rules.
- At most 100,000 characters of comments and as much of descriptions (2,000 a PR), newest first. It names what was cut. 300 PRs take about 1,500 GitHub calls.

**What it takes to propose a change**

- **A new rule:** the same mistake in at least two different PRs, one of them new, each with an exact quote. Every source is linked in the draft. It goes into the topic
  file it fits, else `general.md` (or the root `rules.md` in a repo that has only that). New topics are for people to start.
- **A removal:** a tracked check that now catches the mistake, a name in the rule that is gone from the code, or another rule that covers it.
- **A second session** (your `TP_REVIEW_AGENT`, else the builder again) challenges each one. A rule is removed only on a clear vote.
- **The limits:** 20 rules in total, and the sizes [above](#lessons-from-reviews). At 20 it can still propose a swap.
- **What you turned down stays down.** Closing the draft or deleting a line counts, for the last 20 rules PRs, with `--full` too. A reworded copy can slip through.

**If something goes wrong**

- The run folder it prints holds `rules.patch` and the PR text, `pr.md`. If the push worked and the PR did not open, open it yourself from the branch it names.
- If the rules on the default branch change meanwhile, it stops without pushing.
- It needs the network lock. `copilot` and `external` cannot build here.

No gate runs, because only rule files change. Rules PRs do not show in `status`, and `--revise-all` leaves them alone.

### A check in place of a rule

A rule works only when the agent follows it. When code can see the mistake, such as a package that must not import
another, `--learn` may draft a check for `scripts/check-repo.sh` instead, at most one a run. The gate then catches
the mistake every time, and the check's message says what to write instead. It comes as a PR of its own:

- **Tested first.** The runner runs the check in a box, with no network and no sign-in, on the code of each PR the
  rule cites. It must flag the mistake in the commit a comment was made on, one of the PR's newest 10 commits or the code
  before it, in a file the PR changed. The PR as merged must no longer have it, nor add anything the check flags.
  The new `check-repo.sh` must also print, on today's code, what the old one and the check print on their own. A check
  that fails this, changes a file, prints no file name or runs past a minute is dropped with the reason, and so is one
  the second session does not keep. Its rule is then suggested as a rule.
- **Your checks stay as they were.** They run first, as a process of their own, with the same exit status; the new
  one goes beside them. A repo with no `check-repo.sh` gets one.
- **Old violations do not fail the gate**, which stops only new ones. The PR lists up to 20 of them.
- **Always a draft**, also with `TP_PR_READY=1`, because a model wrote the code. Read it, then merge or close it.
  Once closed, it is not suggested again, as a check or as a rule. A private repo with no draft PRs can't have it
  opened: the run says which branch it pushed.
- The rules PR goes first. If it fails, no check PR is opened, and the next run starts from the same place.
- While a check PR is open, later runs suggest rules only. An open rules PR still stops the run.

Saved as `check.patch` and `check.md` in the run folder. A repo whose gate has no `check-repo.sh` step (Node, a
Makefile) or whose gate is not in git (a local kit) gets rules only, and the run says so.
