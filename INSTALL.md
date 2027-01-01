# Install ticket-to-pr in a repo

Follow these steps yourself, or hand them to your coding agent:

> Install ticket-to-pr on `<path to repo>` by following
> https://github.com/ljammula/ticket-to-pr/blob/main/INSTALL.md. Tell me what you set up; if you used --commit, open a PR and do not merge it.

Signing in is a person's job: an agent never handles tokens. Installing needs no sign-in; running tickets does
([README](README.md#sign-in-an-agent-once-per-mac)).

**Local or committed kit.** `--local` puts the kit in `.ticket-to-pr/kit/`, ignored through `.git/info/exclude`:
every path below (`scripts/check.sh`, `AGENTS.md`, ...) is inside that folder, there is no branch or install PR
(skip step 7), `.gitignore` is untouched and the pre-push hook is skipped. `--local --commit`, and Actions, put
the files in the repo to merge and share; a repo that has a committed kit keeps it.

Needs a clean git checkout you can push a branch to, and a Mac with [Homebrew](https://brew.sh) (Go, Python,
Node) or Actions (Go, Python; also do step 6).

**Your own git.** On every Mac that runs tickets or checks out their branches, run
`git config --global safe.bareRepository explicit` (the runner needs git 2.43 or later, which reads `.gitattributes` from the base commit and not from the agent's files, and stops without it; `ticket-to-pr doctor` says; before 2.45
it also stops git commands you run inside a `.git` folder, which the runner never does): git then never takes
a folder for a repository of its own unless you name it (`--git-dir`). A folder holding `HEAD` with `refs` and
`objects`, or with a `commondir` file naming a folder that holds them, is one to git even with no `.git`, and
its config can run a program (`core.fsmonitor`) on your next `git status` there.
The guard refuses such folders in a change; this setting covers a branch that reached you some other way.

The scripts are written for the bash macOS ships (3.2) and run on a Mac: under bash 3.2.57 on macOS 26 (Apple
silicon), the runner's test suites (`tests/local.sh`, `install.sh`, `gates.sh`, `eval.sh`, and `stacks.sh --live` with
`STACKS_WHERE=host`, the gates on the host as a pre-push hook runs them), `ticket-to-pr --gate-only` and ticket runs
passed.

## 1. Add the kit

```bash
cd <repo>
git switch -c chore/ticket-to-pr-kit    # committed kit only
curl -fsSL https://raw.githubusercontent.com/ljammula/ticket-to-pr/main/get.sh | bash -s -- --local
```

Leave out `--local` for Actions. Options: `--stack go|python|node` (if detected wrong);
`--make "<targets>"|none` (the gate runs these make targets, then the stack's audit; `none` keeps the kit's own gate);
`--review ...` (step 5; a terminal asks, an agent gets the default); `--docs <dir>` (where the standards go;
default: where they are, else `doc/` if the repo has it and no `docs/`, else `docs/`); `--hook` (a pre-push hook
running the gate, in the box when the runner is installed; `git push --no-verify` skips it; it judges the commit, never uncommitted changes: without the runner, a folder that has some is judged in a temporary worktree, which lacks the files git ignores; the gate and the runner ignore git's own variables such as `GIT_DIR`, so a push from a linked worktree leaves it as it was; a push that names another repository with its own `GIT_DIR` is refused, with the way out); `--commit` (with `--local`: put the kit in the repo).

It never overwrites a file that exists. It:

- puts the kit in `~/.ticket-to-pr` (`TICKET_TO_PR_HOME` picks another folder), or updates it;
- with `--local` on a Mac: installs colima, docker, docker-compose, jq and gh if missing, creates the
  VM (`colima start ticket-to-pr`, sharing [two folders](local/README.md#what-the-vm-sees), not your home; neither colima nor the VM when a docker such as Docker Desktop
  already answers: the runner uses that, untested, so run `tests/egress-live.sh` once; when that docker does not
  share the two folders, or Docker Desktop is installed but stopped, it stops and says what to do;
  `TICKET_TO_PR_COLIMA=1` makes the VM anyway, beside your docker), adds the command `ticket-to-pr`, and links the `ticket-to-pr`
  skill into `~/.claude/skills`, `~/.codex/skills` and `~/.copilot/skills` for the agents present
  (never replacing a folder of that name);
- adds `scripts/check.sh` (the gate), `AGENTS.md`, `CLAUDE.md` (on Actions or with Claude as reviewer),
  `docs/engineering-standards.md`, the `tdd` and `before-done` skills in `.agents/skills/` (`.claude/skills` is a link to it), `backlog/` with
  the ticket template, and `.gitignore` lines (scratch files, `.ticket-to-pr/plans/` where plans wait, and
  `backlog/plans/`, where they waited before). A make gate's `scripts/check.sh` records the targets it was installed
  with, so uninstall keeps one whose `MAKE_TARGETS` you edited. Installing again over an unedited gate from an
  older kit brings it up to date (as `update` does); anything else that exists is kept.

The runner (and the Actions path) opens its PRs as drafts, for a person to mark ready after reading the change.
A draft holds back only the jobs that check for drafts: GitHub runs any other `pull_request` job on it. Make
the repo's CI jobs that hold secrets or run the change's code on the open network skip drafts
(`if: github.event.pull_request.draft == false`, with `ready_for_review` among the `pull_request` types; see
[local/README.md](local/README.md#ci-and-drafts)). The kit's `ci.yml` gate and `claude-review.yml` already do, and
its `claude.yml` (`@claude` fixes, which can push) runs on neither a draft, a PR from a fork nor a comment
the runner posted (those start with `<!-- ticket-to-pr` and may quote the agent's words). It gives Claude the
comments of the person who asked and of the review bots only; to add teammates, pass their logins and the bots' as
`comments-from` (`with:`, see `fix.yml`). It does not run on a PR that changes `.agents/`, what a link
in it leads to, `rules.md` or `REVIEW.md`, whose skills and rules it would follow: it says so on the PR, and a person makes that fix. `install.sh --update`
names an older `claude.yml` that still does, and replaces it where you never edited it.
`TP_PR_READY=1` (on Actions, the repo variable `TP_PR_READY`) opens them ready instead: only for a repo whose CI
holds no secrets and runs nothing on the open network.

A draft holds back nothing that runs on a push. A workflow with `on: push` (or `on: [push, pull_request]`) and no
branch filter runs as soon as the runner pushes a ticket's `ticket/...` branch, before any PR, with the repo's
secrets: give each such trigger `branches: [main]` (or `branches-ignore: ['ticket/**']`); `on: create` runs then
too. A `workflow_run` workflow that checks out the run's head (`github.event.workflow_run.head_sha`) runs the
change after CI on the draft, with the repo's secrets, and no draft check holds it (the event carries no PR):
give it `branches-ignore: ['ticket/**']` under `workflow_run:`. `ticket-to-pr doctor` reads the workflows on the
default branch and names: each whose push trigger lets `ticket/**` through; each `pull_request` job whose own
`if:` does not mention `draft` (nor `needs:` a job whose does) and that holds secrets (in the job or at the
workflow's top level, as an `env:`; `GITHUB_TOKEN`, which every job has, aside) or runs the change's code: a
`run:` step, a local action, a called workflow, or, after a checkout, any action but `actions/checkout`,
`setup-*` actions (except `setup-python` with `pip-install`), `cache`, `upload-artifact`, `download-artifact` and the kit's trufflehog (`cypress-io/github-action`,
`docker/build-push-action` and the like run the change); each `pull_request_target` job without that check that
checks out the PR's head; each `workflow_run` job, when the branch filter lets `ticket/**` through, that checks
out the run's head or takes its artifacts (`workflow_run.id`) with secrets or a `run:` step; each
`issue_comment` job that checks out a PR's head (the runner's comments go out as you; it breaks a `/` that
starts a line, so start such a workflow only on a command that begins the comment, `startsWith`); a head
checkout it can only suspect (a head sha put in `env:` and a checkout of a computed `ref:`); each file with a
draft check whose `pull_request` types leave out `ready_for_review`; and each it cannot read for sure (a flow
mapping such as `on: {push: ...}` or a job written as one, an anchor): check those by hand. A head named only
elsewhere (a concurrency group, a message) is no checkout. Its reading is loose (an `if:` that mentions `draft`
anywhere counts as the check), so read each job that holds secrets.
`--gate-only` (step 3) warns of them too. The kit's own workflows already filter their push triggers and check
for drafts.

## 2. Make `scripts/check.sh` the repo's real gate

Every ticket must pass `scripts/check.sh` before its PR opens. It runs in a container with no keys. The kit's
gate per stack, and what each check judges ("new" means compared with the base, line numbers aside, so moved code
is not new):

| Stack | Check | Judges |
|---|---|---|
| Go | modules | the root module, every module holding a file the change touches (nearest `go.mod`), and every module that builds against one whose Go code the change touches (its `go.mod` `replace`s it with a local path, or a `go.work` uses both); each runs the checks below, and a `TP-NOTE` names the modules left out. With nothing changed, every module (one with no Go files of its own is skipped) |
| | `go mod tidy -diff` | fails only if the base passes it |
| | `go vet ./...` | whole module: fails on a finding the base lacks, or if only the base passes |
| | gofmt | the changed files; a file already unformatted on the base is not judged |
| | golangci-lint | issues on the lines the change edits (`--new-from-rev`); when it cannot run, and fails the same way on the base (a config it cannot load), a `TP-NOTE` says it judged nothing |
| | unused code | `unused` on the whole packages the change touches: a helper whose last caller it removed fails, though its line is unchanged |
| | build, tests | `go build`, `go test -race` with coverage (`COVERAGE_MIN` per module): everything, old failures included; a test `go test -json` reports failed fails the gate even when `go test` exits 0 (a `TestMain` that calls `os.Exit(0)` after `m.Run`). In a package whose test files the change touched, or whose test build imports a package the change touched (a shared `TestMain` or precondition helper), every `TestXxx` its files define (for this build, on the base or with the change) must have run: a `TestMain` that skips `m.Run`, or a build tag, fails the gate unless those tests did not run on the base either. Tests in files tagged `//go:build !race`, which the race run leaves out, run once without `-race` and must pass. A test or subtest that passes on the base and is skipped with the change (`t.Skip`, or a helper's `tb.Skip`) fails the gate, and so does a test the change adds that is skipped, or that is in a test file the gate's build leaves out (a `//go:build` tag it never sets), while a test the base ran in that package has no result (a renamed test that skips itself or hides behind a tag). A failing `go test` is rerun up to `GO_TEST_RERUNS` times (default 2; 0 turns reruns off); a pass on rerun passes the gate, with a `FLAKY` `TP-NOTE`, only when no failed test is in a test file the change added or edited and each also fails on the base in one of 3 runs. Never rerun: a build failure, a race the detector reported, a `go test` timeout. Tests a person set aside in `.ticket-to-pr/flaky-tests` (read from the base, never the change; see step 3): when every failed test, or every test running when a crash that names it killed the package, is listed there and in no test file the change added or edited, the failed packages rerun once without them (`go test -skip`, Go 1.20+), which must pass, with a `QUARANTINED` `TP-NOTE`; a race, a build failure or any other failing test is never excused, and nothing is set aside with no base. The repo's own `make test` is never rerun |
| | govulncheck | advisory: never fails |
| Python | ruff, ruff format | the changed files: only issues the base lacked fail (F811's "from line N" moves with the code). ruff and pip-audit are pinned (`RUFF_VERSION`, `PIP_AUDIT_VERSION` override them). A change that adds a package source (`uv.toml`, `[tool.uv]` sources, a `--find-links` or index line) fails; an edited `uv.lock` installs with `--locked`; mypy settings come from the base |
| | mypy | if configured (a mypy config, or a pre-commit `mypy` hook): on the config's `files`, else the hook's files and args, else the package (`src/<pkg>` or a top-level one) and the test folder, never `.`; fails on an error the base lacks, or if it passes on the base. If mypy stops before checking anything (exit 2, "errors prevented further checking") on the base too, a `TP-NOTE` says it checked nothing; if only with the change, it fails |
| | Pythons | one: the box's. A `TP-NOTE` names a tox or nox matrix or a `requires-python` range the gate did not run |
| | pip-audit, pytest | pip-audit: advisory, run right after the install so the log ends with the tests. pytest: everything, and every test the base collects whose file and `def` the change keeps must run (a `conftest.py` that deselects it fails); a test that runs on the base and is skipped or xfailed with the change fails, however the skip is spelled, and so does a test the change adds that is skipped, or a new module skipped whole (`pytest.skip(..., allow_module_level=True)`), while a test the base ran in that folder is gone (a module the base skips too, unedited, is left out). A base test missing by name counts as ran only through a test of the same name in the same file under a class the base lacks (a renamed class), or, when its file no longer defines it, one of the same name and class that ran in another file of its folder (a moved test), one for one. If the gone tests cannot be rerun on the base, each counts as one the base runs. A failure or error in the JUnit report fails the gate even when pytest exits 0 (a hook that forces exit 0) |
| Node | lint script | whole repo; if it fails on the base too, ESLint judges only new errors in the changed files. The lint, format and typecheck scripts come from the base's `package.json`: a change that edits them, adds a pre/post script, or edits `.npmrc`, `.yarnrc*`, `.pnpmfile.cjs`, `pnpm-workspace.yaml` or `.yarn/` fails; edits to the build or test scripts or `tsconfig` get a `TP-NOTE` |
| | format | the format check script (`format:check` and the like, or one running `prettier --check`), else the `format` script: fails if it fails or rewrites a file (put back after), unless the base fails it too; then only a file it rewrites that the base leaves alone fails |
| | typecheck | the `typecheck` script, else `tsc --noEmit`: fails on a `TSnnnn` error the base lacks (path, code and message compared), or if only the base passes |
| | build, test, audit | the scripts as they are; the audit is advisory and runs before the tests. With vitest, jest, `node --test` or mocha, the test script's command runs again with a JSON report on the change and on the base (for `node --test` and mocha through the gate's own reporter, put in place of the script's; on the base copy the base's own `prepare`, `build` and `pretest` scripts and the commands its test script runs before the test command run first): a test that passes on the base and now is skipped, or did not run while its file still has it, or still has its file unedited while no test data changed (both fail as "did not run"), fails the gate (a config `exclude` or `roots`, a mocha spec, an `if` or a no-op `describe` around it), and so does any test that fails with the change unless the base fails that same test, even when the script exits 0. A test regrouped under a `describe` is matched by file and title, and one whose title holds a date, a time, a long number or an id (`new Date()`, `Date.now()`) by its title with those masked; in an unedited file that ran at least as many tests as on the base, none failing and its new titles all passing, other titles that differ are taken as built at run time, with one `TP-NOTE` for the file. A test gone from its file may be paired, one for one, with a new test that ran and passed in a file the change added or edited and matches it (a renamed or moved test, named in a `TP-NOTE`): the same title, or a like title (one contains the other) in the same file or a file of the same base name, in every round; a skipped stand-in fails. A gone test with no stand-in fails when the change adds a skipped or todo test, or an edited test file has a new test with no result (one the runner never runs there), where a renamed copy could hide (a spec of another runner the run does not collect, one that imports Playwright,
Cypress or, under another runner, `node:test` at the start of a line, or a `.cy.*` file in a repo with a Cypress config, is not counted and is
named in a `TP-NOTE`), or when such a spec holds a stand-in for it (a test with the same or a like title, or 80% of
its body's lines): it moved where the gate does not run it; otherwise it is taken as deleted, with a `TP-NOTE`. A base run that ran no test, had a test file fail, or had tests fail that pass with the change gets a `TP-NOTE` that the base was not fully compared. Non-test code that adds `expect.extend`, `vi.mock`, `jest.mock` or reads `VITEST`/`JEST_WORKER_ID` gets a `TP-NOTE`. Under `node --test`, a test file the change adds or edits that defines tests and gives a result for none of them (a hook that calls `process.exit`) fails. Other runners (a wrapper script, `tsx --test`, ava) get a `TP-NOTE` that the tests were not compared with the base |
| | Node version | one: the box's. A `TP-NOTE` names an `.nvmrc`, `.node-version` or `engines.node` it does not meet |

Every check that is skipped or downgraded (an old failure not judged, a stand-in, a missing tool, an advisory that
failed or did not run, make targets with no lint target) prints one line starting `TP-NOTE: `, which the runner copies into the PR's top warning.

**The repo's own checks.** A shared gate can't know a rule like "amounts are never floats". Don't edit `scripts/check.sh` for
it: an edited gate no longer gets the kit's fixes. Where it goes:

- **Go and Python (the kit's gate):** `scripts/check-repo.sh`, which the gate runs as a step. For example:

  ```bash
  #!/usr/bin/env bash
  cd "$(dirname "$0")/.." || exit 1
  ! grep -rnE --include='*.py' 'amount.*float' src | sed -E 's/^([^:]*:[0-9]+:).*/\1 use an int of cents, as in src\/money.py/' | grep .
  ```

- **Node:** the `lint` script. **A repo with a Makefile:** a target in `MAKE_TARGETS`.

How `check-repo.sh` is judged and written:

- It fails the gate on a line that the base's output lacks, line numbers aside. What fails on the base too is a `TP-NOTE`. So
  print one line for each violation, and no count, time or other text that changes from run to run.
- The agent reads that line and fixes from it: name the file and line, and say what to write instead.
- `ticket-to-pr --learn` can suggest one from your merged PRs, in a draft PR of its own.
- Make it executable (`chmod +x`). One that can't run, lacks a command or fails without a word fails the gate.
- Keep its helper files under `scripts/` too: a ticket can't change anything there, and it can elsewhere.
- With a local kit it goes in `.ticket-to-pr/kit/scripts/`. Git has no copy of it there; uninstalling the kit keeps it.

Before the gate, the runner's guard refuses what no gate run can judge (the full list is in
[local/README.md](local/README.md#what-the-guard-refuses-and-names)), among it: a test taken out, skipped or focused (in JS also by an option,
`{ skip | only | todo | fails }`, and `.serial`, `.failing`, `.skipIf`, `.runIf`; an existing test put under more
conditions than it had (`if`, `else`, `switch`, `while`, `do`, a `for` or `describe.each`/`.for` not over a literal
array, `?`, `&&`, `describe.skipIf`/`runIf`, a `{ skip }` option, or a call through another name than
`it`/`test`/`describe`; a condition edited in place is not a new one), or given a `ctx.skip()`, `this.skip()` or
`t.skip()`; a test function pointed elsewhere: `it`, `test` or `describe` bound in a test file to what may be a no-op
(`c ? global.it : () => {}`, `skip as it`), or assigned on `global`/`globalThis` anywhere); a `return` added to an
existing test (one after an assertion passes only inside a branch that asserts, `if`/`elif`/`else`/`switch`/`case`/`except`/
`catch`, never in the test's own body, a loop, or a `with`/`try`/`finally` block alone); and file names with a
control character, a C1 control, a bidi mark or override, a line separator, a quote or a backslash. A bare `test.js` or `test-*.js` counts as a test file only at the top or in `test/`, `tests/` or
`__tests__/`, or by ava's own patterns in a repo that uses ava.

Known gaps: golangci-lint judges only edited lines, so a linter other than `unused` (or `go vet`) that flags an
unchanged line because of the change is missed; ruff, ESLint and gofmt look only at the changed files; a new file
that repeats an error the base already has elsewhere (a new test in a repo whose typecheck lacks `@types/node`)
counts as new.

**What `--gate-only` proves.** On a branch, or the default branch with commits origin lacks, it compares with where it left origin's default branch, so its commits are the change. With a remote but no base (no `origin`, an empty origin, a shallow clone) everything counts as new, and its last line names the way out (`git remote rename`, `git fetch --unshallow`, or `--no-verify` after a look); only a repo with no remote at all compares with `HEAD`, except in a push. On the default branch in sync with origin there is no change: build, tests, `go vet`, mypy and the
repo's own scripts and make targets run whole, and one red on the base is reported as an old failure, not judged.
A pre-push hook that is already installed stays as it is: delete `.git/hooks/pre-push` and run `install.sh --hook` again to get the new one.
Lint and format have nothing to judge, so they count the whole repo's issues instead and report the count in a
`TP-NOTE` (Go: golangci-lint and gofmt; Python: ruff and ruff format). A gate that passes here can still fail a
ticket on the issues it adds.

| The repo | Do |
|---|---|
| has a Makefile | `check.sh` already runs `check` (or `lint`) and `test`, else `verify` or `ci`, then the stack's audit (advisory); the install prints them. A target already red on the base is reported as an old failure and replaced: on Go and Python by the stack's own lint (new issues in the changed code; as in the Go gate, a `TP-NOTE` names a module where golangci-lint cannot run on the base either) or tests (`go test -race` in each judged module, or pytest); on Node or no stack, a red test target's failing tests are compared with the base's (TAP, node --test, Jest, Vitest, go test, pytest, cargo names, else the failure count) and a new failing test fails the gate, as does output naming neither (on Go and Python too a new failing test name in the red target fails the gate, though the stand-in passes); a red lint target has no stand-in there, so nothing lints the change. If they are not the full lint and unit tests, edit `MAKE_TARGETS` or rerun with `--make "<targets>"`; with no lint target among them (`lint*`, `vet*`, `fmt*`, `format*`, `style*`, `check*`, `verify*`, `ci`, `static*`), a `TP-NOTE` says nothing lints the change. On Go, the packages the change touched, and each whose test build imports one (a shared test helper), run `go test -json` once more after the targets, even when they pass (or the stand-in's run is read): no test may fail, even with `go test` exiting 0 (a `TestMain` that calls `os.Exit(0)` after `m.Run`), every test their test files define must run (a `TestMain` that skips `m.Run` passes `make test`), none that passes on the base may be skipped, and a test the change adds that is skipped or left out by a build tag, while a base test of its package is gone, fails; the stand-in's `go test` reruns, and sets aside `.ticket-to-pr/flaky-tests`, as the Go gate's does (`GO_TEST_RERUNS`), the targets themselves never. The targets run, here and on the base, with `GOFLAGS=-skip=^(<the listed tests>)$`, so a listed test never makes a target red (a `QUARANTINED` `TP-NOTE` says so; a Makefile that sets its own `GOFLAGS` or `-skip` overrides it). On Python, each pytest the targets run (and the stand-in's) records what it ran through a plugin the gate adds with `PYTEST_ADDOPTS`: a test the same targets collect on the base that the change keeps must run, and one that runs on the base must not be skipped or xfailed (a pytest the plugin cannot reach, such as inside tox, is named in a `TP-NOTE`, not compared). A test the report shows failed fails the gate even when the target exits 0, unless the base fails that same test (a new test the base lacks counts as new). Tests run by `python -m unittest` are recorded the same way, through a `sitecustomize` the gate puts first on `PYTHONPATH`, and the same targets run on the base: a test that ran there and is now skipped or missing, while its file still defines it, fails the gate (a test missing by name counts as ran only through a test of the same name in the same file under a class the base lacks, one for one, so a renamed `TestCase` counts as ran but one that stops being a `TestCase` does not; a test the change adds that is skipped while a base test in its folder is gone fails, under pytest as in the Python gate: a moved test that runs is not gone, a new module skipped whole counts). The recorders read where to write when they load, so a test that clears the environment is still recorded. The Python install follows the Python gate's: `uv sync` with all extras and groups from `uv.lock`, else the `dev`, `test`, `tests` and `testing` extras and the dependency groups. When nothing at all is recorded with the change, the targets run on the base with recording on, and tests that ran there and the change keeps fail the gate. A target red on the base is run there in a git checkout of the base, so one that calls git (`git diff --exit-code`) behaves as on the change (every gate's base copy also gets the files only `.git/info/exclude` hides, such as the kit's gate, and the gate's `node_modules` and `.venv`, so the two trees differ only by the change); but a target red on the base for any reason (a network check such as `govulncheck`) hides every other check inside it: split such a target out of `MAKE_TARGETS`. A target that starts containers (`docker compose up`) cannot run in the container: give it services or leave it out. |
| has a full check elsewhere (a CI job) | Replace the body of `check.sh` with the same commands, then add the stack's audit (`govulncheck`, `pip-audit`, `npm audit`). Do not weaken or duplicate the repo's checks. |
| has no check | Keep the kit's `check.sh`; point its `cd` at the code. Go: set `COVERAGE_MIN` to today's coverage. |
| needs a database or broker | Add `.ticket-to-pr/compose.yml` with the services, no secrets. The container reaches each by service name (`db:5432`), not `localhost`. `ticket-to-pr doctor` warns when the repo has a compose file and the box none; a failed gate whose log shows refused connections says so. |
| reads service URLs or other settings from the environment | Put them in `.ticket-to-pr/env`, one `NAME=value` per line (docker's `--env-file`), no secrets: the agent and the gate get them. |
| needs real keys | Keep them out of `check.sh`. Put them in `scripts/check-live.sh` and the key names in `.ticket-to-pr/secrets`; they run only through [`live.sh`](local/README.md#tests-that-need-keys) after a person reviews the PR. |
| is big | If step 3 fails with exit 137 (out of memory), set `TP_BOX_MEMORY=6g` (or more) in `.ticket-to-pr/config`. |
| builds or reviews with another agent or model | Set `TP_AGENT`, `TP_MODEL`, `TP_REVIEW_AGENT` or `TP_REVIEW_MODEL` in the `.ticket-to-pr/config` the install wrote (all commented out), or in your own `~/.config/ticket-to-pr/config` for every repo; no secrets ([Settings files](local/README.md#settings-files)). |
| has risky paths (schema, migrations, protos, money, auth) | List them in `.ticket-to-pr/plan-paths`, one glob per line: a `plan: auto` ticket touching them waits for review. |
| wants plans on small tickets too, or none at all | Easy tickets skip the plan by default. Set `TP_PLAN_EASY=review` (or `TP_PLAN=skip` for every size) in `.ticket-to-pr/config`: a ticket with no `plan:` line follows it. |

Where runs read `compose.yml` and `env` from: the default branch with a committed kit (an unmerged file
has no effect); with a local kit, your checkout's copy unless the default branch tracks the file. `ticket-to-pr
--gate-only` reads your working tree, so try a new file with it before you merge it. `ticket-to-pr doctor`
says which file it found and where runs read it from.

With services, use their names when they resolve, and the repo's own setup elsewhere:

```bash
if command -v getent >/dev/null && getent hosts db >/dev/null; then   # inside the runner
  TEST_DATABASE_URL='postgres://app:app@db:5432/app?sslmode=disable' make verify
else
  make verify-db                                                     # a laptop with Docker
fi
```

The container has `psql` and the Postgres client tools; for other system tools build an image `FROM
ticket-to-pr-agent:9` and set `TP_IMAGE`.

## 3. Prove the gate passes

Run `ticket-to-pr --gate-only` until it prints `GATE PASSED`, and read its `TP-NOTE` lines in the log: they list
what the gate did not judge (step 2 says what `--gate-only` proves). Then run `ticket-to-pr --gate-only --prove` once: it plants a failing test for each language and says whether
the gate caught it. It costs one more gate run per language, and no tokens. Fix a `NOT CAUGHT` before the first ticket. If it fails on the default branch as it is, do not
hide it: bump a dependency with a new advisory in this PR; anything bigger becomes the first ticket, "make the
gate pass on main". Run that ticket with `--no-base-gate` (or `TP_BASE_GATE=off`): the base gate would otherwise
stop every ticket on a red default branch before any agent starts (`BASE GATE FAILED`). A `TP-NOTE` line, and a
note in the PR's warnings, say it was skipped; the ticket's own gate still has to pass. Drop the flag once it is merged.

A Go test that fails here under load and passes alone (a 100 ms timeout under `-race`) is fixed, or set aside on
the default branch in `.ticket-to-pr/flaky-tests`: one top-level test per line (or an `Example`, `Fuzz` or
`Benchmark` name), `TestName` or `<import path> TestName`, `#` for comments, with a line on why and a ticket to
fix it. Commit it (`git add -f` where `.ticket-to-pr/` is ignored, as with a local kit): the gate reads the base
commit's copy only, and the agent cannot edit it (`.ticket-to-pr/` is protected); each PR where a listed test
failed and was skipped says so in a `QUARANTINED` `TP-NOTE`. A listed test is skipped, not judged: if it would
have caught a real regression in a change, that change ships anyway, with only the `QUARANTINED` note to say the
test did not count (`make` targets never run it at all). The list is a trade a person makes in writing: keep it
short, give each line a ticket, and delete the line when the test is fixed.

## 4. Describe the repo in `AGENTS.md`

Write above the kit's block; never edit between `ticket-to-pr:begin` and `ticket-to-pr:end`. Give what the repo
does (2-3 sentences), the layout, the rules that come with the code (boundaries, generated files, naming) and
the build, test and run commands; link to the README and Makefile. The agent cannot change `scripts/`,
`Makefile`, `AGENTS.md`, lint settings or the kit's files (the gate depends on them): the owner changes
`scripts/` by hand.

## 5. Pick the reviewer

Every reviewer applies the Code Review Rules in the kit's block of `AGENTS.md`. `--review` takes one or several
(`copilot,codex`):

| `--review` | Who | Turn it on |
|---|---|---|
| `claude` (default on Actions) | Claude, every PR | Install the Claude GitHub App; secret `CLAUDE_CODE_OAUTH_TOKEN` |
| `copilot` | Copilot code review | Settings > Rules > Rulesets > "Automatically request Copilot code review" |
| `codex` | Codex code review | Connect the repo to Codex; turn on Automatic review |
| `none` (default with `--local`) | you | nothing |

Only `claude` adds a workflow (`.github/workflows/claude-review.yml`); to change later, add or delete it, or
flip the tool's setting. To pick Claude's review model, give the job `with: { model: sonnet }` in
`claude-review.yml` (empty or absent: the action's default).

## 6. GitHub Actions only: secrets and settings

Turn on Actions and install the [Claude GitHub App](https://github.com/apps/claude). A person sets secrets in
their own terminal with `gh secret set NAME -R <owner>/<repo>`:

| Secret | When | Value |
|---|---|---|
| `CLAUDE_CODE_OAUTH_TOKEN` | always | from `claude setup-token` |
| `TICKET_APP_PRIVATE_KEY` | always | the publishing app's private key: `gh secret set TICKET_APP_PRIVATE_KEY -R <owner>/<repo> < key.pem` (steps below) |
| `TICKET_BOT_TOKEN` | only with no app | the old way: a long-lived token that can push and open PRs on this repo. Used only when the app is not set; delete it once the app works |
| `CODEX_AUTH_JSON` or `OPENAI_API_KEY` | Codex | `gh secret set CODEX_AUTH_JSON -R <owner>/<repo> < ~/.codex/auth.json`; again after `codex login` refreshes |
| `COPILOT_GITHUB_TOKEN` | Copilot | fine-grained, only **Copilot Requests**, repository access "Public repositories" (steps: top of `local/agents/copilot.sh`). The GitHub App sign-in is for the local runner only: its tokens last 8 hours |

Require the checks `gate` and `secret-scan` in branch protection (step 7).

**The publishing app.** The `publish` job opens the PR with a token it mints for each run from a GitHub App: it
reaches this repo alone, holds only the permissions below, lives at most an hour and is revoked when the job
ends. Nothing long-lived that can push sits in the repo's secrets but the app's key, which the job only hands
to `actions/create-github-app-token`. A person sets it up once:

1. Create the app: github.com/settings/apps/new (for an org: github.com/organizations/<org>/settings/apps/new).
   Name it anything unique (e.g. `<owner>-ticket-bot`); homepage: the repo's URL; under Webhook, untick
   **Active**; "Where can this GitHub App be installed?": **Only on this account**.
2. Repository permissions, nothing else: **Contents** read and write (push the ticket branch), **Pull requests**
   read and write (open the PR), **Commit statuses** read and write (the `ticket-gate` status). **Metadata**
   read-only comes with them. No organization or account permissions.
3. Create it, copy its **Client ID** (starts with `Iv`), then **Generate a private key** (a `.pem` downloads).
4. **Install App** on your account, **Only select repositories**: the repos that run tickets.
5. In your own terminal, for each such repo:
   `gh variable set TICKET_APP_CLIENT_ID -R <owner>/<repo> -b <client id>` and
   `gh secret set TICKET_APP_PRIVATE_KEY -R <owner>/<repo> < key.pem`. Then delete the `.pem`; the app can
   make a new key at any time.
6. Run a ticket. Its PR now comes from `<app name>[bot]`; then `gh secret delete TICKET_BOT_TOKEN -R <owner>/<repo>`
   and revoke that token.

With only one of the variable and the key set, publishing stops and names the missing part. With neither, it
falls back to `TICKET_BOT_TOKEN` with a warning, and stops when that is missing too.

## 7. Open the PR and protect main (committed kit)

Commit, push and open a PR titled `chore: ticket-to-pr kit`; say what `check.sh` runs and that it passed in step
3. A person merges it. Then protect `main`: require a PR, the repo's CI check and up-to-date branches, keeping
existing protection.

Optional board: `gh project link <number> --owner <owner> --repo <owner>/<repo>`, one issue per ticket, `Closes
#<issue>` in the ticket. The PR carries it: the card moves to In Progress when the PR opens and to Done on
merge.

Done when: `GATE PASSED` on the branch you open; no file you added holds a secret and `check.sh` reads none;
`AGENTS.md` describes this repo; you merged nothing, unless the owner said to.

## Update and uninstall

```bash
ticket-to-pr doctor           # is this Mac and repo ready? each problem comes with its fix
ticket-to-pr update --check   # what is out of date? (with the kit behind: against the new kit)
ticket-to-pr update           # update the kit, then this repo's kit files
```

Only `update` changes anything. Without the command: `git -C ~/.ticket-to-pr pull`, then
`~/.ticket-to-pr/install.sh --update [--check] <repo>` (`--check` exits 1 if stale). It touches shared files
(standards, skills, ticket template, the `AGENTS.md` block) and `scripts/check.sh` only while nobody edited it.
A gate is unedited when it equals a version of the kit's gate from the kit's git history (a make gate with the
`MAKE_TARGETS` it records): `stale     scripts/check.sh (kit <old>, current <new>)`, which `update` replaces,
keeping its targets; `doctor` warns about it too, since tickets are judged by the older gate until then. An
edited gate shows as `edited    scripts/check.sh (edited, behind the kit: ...)` with a `diff` command that
shows what the kit's current gate has: port what you want by hand; `update` never overwrites it. A committed
gate reaches tickets once merged: `doctor` says when the default branch's differs from your checkout's. For
`stale` or `missing`: run `update`, review the diff, open a PR (a local kit has nothing to commit: `update` is all). `differs` on
`.golangci.yml` or `.claude/settings.json` is information: the repo tunes those; compare by hand when you want
the kit's changes. Matching older versions needs the kit's history: a kit copied without git, or a shallow clone
(`git -C ~/.ticket-to-pr fetch --unshallow`), may read an unedited older file as edited, and `update` and
`doctor` say so.

On Actions, workflows update through the `@v2` tag. A repo on `@v1` changes `@v1` to `@v2` in
`.github/workflows/ticket.yml` and copies the `agent` and `model` inputs from [the
template](template/.github/workflows/ticket.yml).

**Skills.** The kit's two are in `.agents/skills`, where older kits had them in `.claude/skills`; both places work. `update`
moves its own unedited copies there and links `.claude/skills` to it. On Actions, update a repo only once `v2` has this change.
It never moves the repo's own skills: while `.claude/skills` holds some it prints the commands that do, and makes no link. It
stops, changing nothing, where `.agents/skills/tdd` or `before-done` is not the kit's. Install, `update` and `doctor` warn when
the repo's `CLAUDE.md` does not bring in `AGENTS.md` (a line `@AGENTS.md`): Claude Code run by hand then never reads it.

**Uninstall from a repo:** `ticket-to-pr uninstall --check`, then `ticket-to-pr uninstall` (or
`~/.ticket-to-pr/install.sh --uninstall [--check] <repo>`). It removes the unedited files the kit added (as this
kit version or an older one in its history wrote them), its
`AGENTS.md` block (and the file if only the stub is left), a one-line `CLAUDE.md`, its `.gitignore` lines and
pre-push hook. Edited files stay and are listed, as do tickets, plans and `.ticket-to-pr/` settings. Nothing is
committed: review the diff, open a PR.

**Uninstall from the Mac**, when no repo uses it (the brew tools stay):

```bash
docker rmi ticket-to-pr-agent:9 ticket-to-pr-agent:8 ticket-to-pr-agent:7 ticket-to-pr-agent:6 ticket-to-pr-agent:5 ticket-to-pr-agent:4 ticket-to-pr-agent:3 ticket-to-pr-agent:2; ticket-to-pr clean; docker volume ls -q --filter name=tp-cache --filter name=tp-gate-cache --filter name=tp-live-cache | xargs -r docker volume rm
colima delete ticket-to-pr
rm -r ~/.cache/ticket-to-pr ~/.ticket-to-pr ~/.local/bin/ticket-to-pr   # runs, certificates, kit, command
rm -f ~/.claude/skills/ticket-to-pr ~/.codex/skills/ticket-to-pr ~/.copilot/skills/ticket-to-pr
security delete-generic-password -s ticket-to-pr -a CLAUDE_CODE_OAUTH_TOKEN   # once per saved key
# Copilot through a GitHub App kept three: COPILOT_APP_CLIENT_ID, COPILOT_APP_REFRESH_TOKEN, COPILOT_APP_TOKEN
for k in COPILOT_APP_CLIENT_ID COPILOT_APP_REFRESH_TOKEN COPILOT_APP_TOKEN; do security delete-generic-password -s ticket-to-pr -a "$k"; done
```

When one mistake shows in two PRs, fix the system (a lint rule, a `check.sh` check, an `AGENTS.md` rule) and
note the PR that caused it, so the rule can be removed later.
