
<!-- ticket-to-pr:begin (kit-owned; install.sh --update replaces this block) -->
## The gate

`./scripts/check.sh` runs tidy, gofmt, vet, golangci-lint (only issues new since `main`), build,
`go test -race`, govulncheck, and the integration tests if the repo has them. It must pass before
you finish.

## Engineering standards

Every change meets `docs/engineering-standards.md` and the repository's own design guide if it has
one (the guide wins where they differ). A change that works but breaks them is not done.

## Protected files

Never edit, add or delete anything under these paths. The workflow refuses a change that does:
`.github/`, `.claude/`, `scripts/`, `backlog/`, `.golangci.yml` (in any folder), `AGENTS.md`, `CLAUDE.md`,
`docs/engineering-standards.md`, `docs/design-guide/`, `Makefile`.

## How to work a ticket

Tickets are markdown files in `backlog/`.

1. Read the ticket file, this file, the engineering standards and the design guide. Find the code
   the ticket touches, and the patterns around it, before writing anything.
2. Use the `tdd` skill: a failing test for each acceptance criterion, then the code.
3. Use the `before-done` skill before you stop. It includes a self-review against the standards.
4. If the ticket can be read more than one way, take the narrowest reading that meets every
   criterion and list it under `Assumptions` in your summary. Stop without code only when two
   criteria contradict each other or the ticket needs a protected file; explain why in the summary.
5. Never skip, delete or weaken an existing test. If govulncheck fails on a module your change did
   not add or bump, do not upgrade it: say so in the summary.
6. Working a ticket from the Ticket to PR workflow: do not commit, push or open a PR; the workflow
   does that after the gate passes. Asked on a PR (`@claude`): commit and push your fix to that PR's
   branch once `./scripts/check.sh` passes.
7. Finish by writing the summary file named in your instructions: what changed, which test covers
   each acceptance criterion, `Assumptions`, and anything left open.
<!-- ticket-to-pr:end -->
