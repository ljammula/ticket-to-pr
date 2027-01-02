# What the gate checks

The gate is the repo's `scripts/check.sh`. It runs in a container with no keys, on exactly the files the PR would hold, and compares them
with the default branch. For choosing and proving a gate, see [INSTALL.md](../INSTALL.md#2-make-scriptschecksh-the-repos-real-gate); this page is the reference.

- **"New"** means not there on the base (the commit the work starts from), line numbers aside. Moved code is not new.
- **Old failures** are reported, not judged: a ticket fails for what it adds.
- **`TP-NOTE: ...`** is one line for each check that was skipped or judged less. The runner copies them to the top of the PR.

## Go

| Check | Judges |
|---|---|
| `go mod tidy -diff` | fails only if the base passes it |
| `go vet ./...` | the whole module: a finding the base lacks, or a failure only the change has |
| gofmt | changed files that were formatted on the base |
| golangci-lint | issues on the lines the change edits. If it cannot run on the base either, a `TP-NOTE` says it judged nothing |
| unused code | `unused` on the whole packages the change touches, so a helper whose last caller is gone fails |
| build and tests | `go build` and `go test -race` with coverage (`COVERAGE_MIN` per module): everything, old failures included |
| govulncheck | advisory: never fails |

**Modules.** It checks the root module, each module with a changed file, and each that builds against a changed one (`replace` with a local path, or
`go.work`). A `TP-NOTE` names the rest. With nothing changed, it checks all of them.

**Tests that must have run.** The gate also fails when:

- a test failed though `go test` exited 0 (a `TestMain` that calls `os.Exit(0)` after `m.Run`);
- a test did not run in a package whose tests the change touched, or whose test build imports a changed package, unless it did not run on the base either;
- a test that passes on the base is skipped with the change (`t.Skip`, or a helper's `tb.Skip`);
- the change adds a test that is skipped, or hidden behind a build tag the gate never sets, while a base test of that package is gone.

Tests in files tagged `//go:build !race` run once without `-race` and must pass.

**Reruns.** A failing `go test` runs again up to `GO_TEST_RERUNS` times (default 2, 0 turns it off). A pass on a rerun counts, with a `FLAKY` note, only
when no failed test is in a test file the change touched and each also fails on the base in one of 3 runs. Never rerun: a build failure, a detected
race, a `go test` timeout, the repo's own `make test`.

### Flaky Go tests

A Go test that fails here under load and passes alone is best fixed. Until then, a person can set it aside on the default branch in
`.ticket-to-pr/flaky-tests`: one top-level test a line (`TestName` or `<import path> TestName`; `Example`, `Fuzz` and `Benchmark` names too), `#` for
comments.

- The gate reads the base's copy only, and the agent cannot edit it. Commit it (`git add -f` where `.ticket-to-pr/` is ignored).
- When every failed test is listed, and none is in a test file the change touched, the failed packages run once more without them (Go 1.20 or
  later) and must pass. The PR gets a `QUARANTINED` note. A race, a build failure or any other failing test is never excused.
- **A listed test is skipped, not judged:** if it would have caught a real bug in the change, the bug ships. Keep the list short, give each
  line a reason and a ticket, and delete it when the test is fixed.

## Python

| Check | Judges |
|---|---|
| ruff, ruff format | changed files: only issues the base lacked. Pinned; `RUFF_VERSION` overrides |
| package sources | fails on an added source (`uv.toml`, `[tool.uv]` sources, `--find-links`, an index line). An edited `uv.lock` installs with `--locked` |
| mypy | when configured (a mypy config or a pre-commit hook), with the base's settings: an error the base lacks. If it stops before checking anything on the base too, a `TP-NOTE` says so |
| pip-audit | advisory. Pinned; `PIP_AUDIT_VERSION` overrides |
| pytest | everything |

**Tests that must have run.** The gate also fails when:

- a test failed though pytest exited 0;
- a test the base collects, whose file and `def` the change keeps, does not run (a `conftest.py` that deselects it);
- a test that runs on the base is skipped or xfailed with the change, however the skip is spelled;
- the change adds a skipped test, or a module skipped whole, while a base test in that folder is gone.

A renamed class or a test moved to another file of its folder counts as the same test, one for one.

It installs with `uv sync` (all extras and groups) from `uv.lock`, else the `dev`, `test`, `tests` and `testing` extras and the dependency groups. It
runs one Python, the container's: a `TP-NOTE` names a tox or nox matrix or a `requires-python` range it did not run.

## Node

| Check | Judges |
|---|---|
| lint script | the whole repo; if it fails on the base too, only new ESLint errors in the changed files |
| format | the format check script (or one that runs `prettier --check`), else `format`: fails if it fails or rewrites a file. If the base fails too, only on a file that the base leaves alone |
| typecheck | the `typecheck` script, else `tsc --noEmit`: a `TSnnnn` error the base lacks, or a failure only the change has |
| build, test | the scripts as they are |
| audit | advisory |

**Scripts.** Lint, format and typecheck come from the base's `package.json`. A change that edits them, adds a pre or post script, or edits `.npmrc`,
`.yarnrc*`, `.pnpmfile.cjs`, `pnpm-workspace.yaml` or `.yarn/` fails. Edits to the build or test scripts or `tsconfig` get a `TP-NOTE`.

**Tests that must have run.** With vitest, jest, `node --test` or mocha, the gate runs the tests on the change and on the base with a JSON report.
On the base it first runs the base's `prepare`, `build` and `pretest` scripts. It fails when:

- a test fails with the change, unless the base fails the same one, even when the script exits 0;
- a test that passes on the base is now skipped, or did not run though its file still has it (a config `exclude`, an `if` or a no-op `describe`
  around it);
- a test is gone and the change adds a skipped or todo test, or a test the runner never runs, where it could hide;
- a test moved to a file the gate does not run (a Playwright or Cypress spec, for example);
- under `node --test`, a changed test file defines tests and reports none (a hook that calls `process.exit`).

How it matches tests: by file and title. A test regrouped under a `describe`, or renamed or moved with the same or a like title to a changed file, counts as
the same one, one for one, with a `TP-NOTE`. Titles with a date, time, long number or id are compared with those masked. In an unedited file that ran at least as
many tests as on the base, all passing, other titles are taken as made at run time. A test gone with nothing to hide it is taken as deleted, with a `TP-NOTE`.

A `TP-NOTE` also says when the base could not be fully compared, when the runner is another one (a wrapper script, `tsx --test`, ava) so nothing was
compared, when non-test code adds `expect.extend`, `vi.mock`, `jest.mock` or reads `VITEST` or `JEST_WORKER_ID`, and when the container's Node is not the one
`.nvmrc`, `.node-version` or `engines.node` asks for.

## A repo with a Makefile

The gate runs `MAKE_TARGETS`, then the stack's audit (advisory). With no lint target among them (`lint*`, `vet*`, `fmt*`, `format*`, `style*`,
`check*`, `verify*`, `ci`, `static*`), a `TP-NOTE` says nothing lints the change.

**A target that already fails on the base** is reported as an old failure, and something stands in for it:

| | Lint target | Test target |
|---|---|---|
| Go, Python | the stack's own lint, on new issues | `go test -race` in each judged module, or pytest. A new failing test name in the target's output fails too |
| Node, other | nothing: the change is not linted | the failing tests are compared with the base's (TAP, `node --test`, Jest, Vitest, go test, pytest, cargo names, else the number of failures) |

Such a target hides every other check inside it. Take a check that needs the network (`govulncheck`) out of `MAKE_TARGETS`.

**Tests that must have run.**

- **Go:** the packages the change touched, and those whose test build imports one, run `go test -json` once more after the targets, and the rules above
  for Go apply. Targets run with `GOFLAGS=-skip=^(<the flaky list>)$`; a Makefile that sets its own `GOFLAGS` overrides it. Targets are never rerun.
- **Python:** the gate records what each pytest and `python -m unittest` in the targets ran (through `PYTEST_ADDOPTS` and a `sitecustomize` on `PYTHONPATH`), and
  the rules above for Python apply. A pytest it cannot reach, such as inside tox, gets a `TP-NOTE`. A `TestCase` renamed counts as the same one.

A target that is red on the base runs there in a git checkout of the base, with the gate's `node_modules` and `.venv`, so the two runs differ only by the change.

## What `--gate-only` proves

It runs the gate on what a commit of your working tree would hold.

- **On a branch** it judges what the branch changed since it left origin's default branch.
- **On the default branch, in sync with origin,** there is no change to judge. Build, tests, `go vet`, mypy and your own scripts run whole; lint and format only
  count the repo's issues, in a `TP-NOTE`. So a gate that passes here can still fail a ticket on the issues it adds.
- **With a remote but no base** (no `origin`, an empty origin, a shallow clone) everything counts as new, and the last line says how to fix that.
- **With no remote at all** it compares with `HEAD`; in a push, everything counts as new.

Its last line says what it compared with.

## The pre-push hook

`install.sh --hook` adds it, for a kit that is in the repo. It judges the commit you push, never uncommitted changes, in the container when the runner is installed. Without the runner it runs
on this machine, outside any container: in your folder, or in a temporary worktree (without the files git ignores) when you have uncommitted changes. It judges only the checked-out branch. `git push --no-verify` skips it. A push that names another repository with its own
`GIT_DIR` is refused, with the way out. An installed hook is never replaced: delete `.git/hooks/pre-push` and run `install.sh --hook` again for a newer one.

## Known gaps

- golangci-lint judges only edited lines, so a linter other than `unused` or `go vet` that flags an unchanged line because of the change is missed.
- ruff, ESLint and gofmt look only at the changed files.
- A new file that repeats an error the base has elsewhere (a new test in a repo whose typecheck lacks `@types/node`) counts as new.
- What no gate can judge, such as a deleted test, [the guard](safety.md#what-the-guard-refuses-and-names) refuses first.
