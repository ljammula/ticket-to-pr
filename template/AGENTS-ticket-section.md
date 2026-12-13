
## The gate

`./scripts/check.sh` runs tidy, gofmt, vet, golangci-lint (only issues new since `main`), build,
`go test -race` with a coverage floor, govulncheck, and the integration tests if the repo has them.
It must pass before you finish.

## How to work a ticket

Tickets are markdown files in `backlog/`.

1. Read the ticket file and this file. Find the code the ticket touches before writing anything.
2. Use the `tdd` skill: write a failing test for each acceptance criterion, see it fail, then make it pass.
3. Use the `before-done` skill before you stop.
4. Never edit `.github/`, `scripts/check.sh`, `.golangci.yml` or `backlog/` files, never lower the
   coverage threshold, never skip, delete or weaken an existing test. If the ticket seems to need
   one of these, stop and say so in your summary instead.
5. Working a ticket from the Ticket to PR workflow: do not commit, push or open a PR; the workflow does
   that after the gate passes. Asked on a PR (`@claude`): commit and push your fix to that PR's branch
   once `./scripts/check.sh` passes.
6. Finish by writing the summary file named in your instructions:
   what changed, which test covers each acceptance criterion, and anything left open.
