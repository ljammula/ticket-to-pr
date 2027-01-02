# How to open an issue

Use the [problem form](https://github.com/ljammula/ticket-to-pr/issues/new?template=problem.yml). What you write becomes
the ticket an agent works from, and whoever fixes it may have no access to the place where it broke. So the issue has
to say everything.

1. Run `ticket-to-pr update` and try again. Then search the [open and closed issues](https://github.com/ljammula/ticket-to-pr/issues?q=is%3Aissue).
2. One problem per issue. The title says what goes wrong, in about ten words.
3. Fill in every section. Facts first: if you guess at the cause, say that it is a guess.
4. To add something later, edit the issue. Comments do not reach the ticket, and neither does an edit made after the
   ticket was written.

## The format

The form asks for these sections. From the command line, write the same ones to a file:
`gh issue create --repo ljammula/ticket-to-pr --title "Codex cannot find go in the box" --body-file issue.md`

```markdown
### Context

A Go ticket run with Codex loses its first commands to `go: command not found`. I expected it to find
Go, as Claude does on the same ticket.

### Steps to reproduce

1. In a Go repo with the kit installed, run `ticket-to-pr --agent codex T-001`.
2. Read the agent's log: the first `go` or `gofmt` commands fail.

It happens in nearly every run.

### Setup

- Kit: 7e49600
- System: macOS 15, Colima
- Agent: codex
- Network: nothing unusual

### Acceptance criteria

- [ ] A command that Codex runs in the box finds `go` and `gofmt`.
- [ ] The other agents still find both.

### How we'll know it worked

The log of the next Codex run on a Go repo has no `go: command not found`.
```

## Leave out what is private

Issues are public, and GitHub keeps the earlier versions of one you edit. Leave out:

- tokens, keys and sign-ins. If you posted one, revoke it first, then edit it out and delete the old version from the
  issue's edit history;
- the names of employers, clients, colleagues and private repos;
- internal hosts, addresses, paths and ticket numbers, and your home folder's path;
- code and logs that are not yours to share. Do not attach a run folder: it holds the repo's code.

Say what kind of thing it is instead: "a proxy that replaces TLS certificates", not its vendor; `/path/to/repo`, not the
path. `ticket-to-pr doctor` and a run's last lines print paths: cut them. If it only fails in a private repo, make a small
new one that fails the same way.

## Fix one with ticket-to-pr

Nothing starts by itself. You need write access, and a clone of this repo with the kit installed
([INSTALL.md](INSTALL.md), `--local`). For issue 42:

```bash
scripts/claim/claim.sh --lock 42 && ticket-to-pr --issue 42
ticket-to-pr --approve T-GH42
```

1. The first line [claims the issue](AGENTS.md#claim-it-first), turns it into a ticket and plans it. You read the plan, and
   change it if it is wrong.
2. The second builds it, runs the checks and opens a draft PR.
3. You review the PR, mark it ready and merge. The merge closes the issue.

If the first line stops after the claim, fix what it names and go on with `ticket-to-pr T-GH42` (`--issue 42` if there is no
ticket yet). When the author cannot write to this repo, it stops so that you read the ticket and set `status: ready`. A fix
that has to change a protected path (such as `.github/`, `scripts/`, `Makefile` or `AGENTS.md`) ends without a PR: a person
makes that one. More: [Run tickets](local/README.md#run-tickets).
