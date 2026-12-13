
## The gate

`./scripts/check.sh` runs tidy, gofmt, vet, golangci-lint (only issues new since `main`), build,
`go test -race` with a coverage floor, govulncheck, and the integration tests if the repo has them.
It must pass before you finish.

## Engineering standards

Every change meets `docs/engineering-standards.md` (and the repository's own design guide, if it
has one, which wins where they differ). A change that works but breaks the standards is not done.

## How to work a ticket

Tickets are markdown files in `backlog/`.

1. Read the ticket file, this file and the engineering standards. Find the code the ticket touches,
   and the patterns around it, before writing anything.
2. Use the `tdd` skill: write a failing test for each acceptance criterion, see it fail, then make it pass.
3. Use the `before-done` skill before you stop. It includes a self-review against the standards.
4. Never edit `.github/`, `scripts/check.sh`, `.golangci.yml` or `backlog/` files, never lower the
   coverage threshold, never skip, delete or weaken an existing test. If the ticket seems to need
   one of these, stop and say so in your summary instead.
5. Working a ticket from the Ticket to PR workflow: do not commit, push or open a PR; the workflow does
   that after the gate passes. Asked on a PR (`@claude`): commit and push your fix to that PR's branch
   once `./scripts/check.sh` passes.
6. Finish by writing the summary file named in your instructions:
   what changed, which test covers each acceptance criterion, and anything left open.
