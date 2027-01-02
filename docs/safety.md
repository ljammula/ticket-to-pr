# What the agent can reach

For people who review the kit's security, and for agents that change it. Short version:
[README](../README.md#what-the-agent-can-reach).

The agent and the gate each run in a container as your user, with no extra privileges.

| | In the container | Not in the container |
|---|---|---|
| **Files** | the ticket's clone, with a throwaway `.git` | your home, your other repos, the real git directory |
| **Secrets** | a placeholder for Claude's or Codex's sign-in; the other agents' own sign-in | API keys, GitHub and Go credentials, your environment |
| **Network** | a short list of hosts, through a proxy that logs them | everything else |
| **Docker** | the services in `.ticket-to-pr/compose.yml` | the docker socket |

The gate's container has no sign-in at all. Keys reach a container only through [live.sh](#tests-that-need-keys), after you have read the diff.

## The network lock

Each run makes an internal Docker network with no route out, and one proxy container that is also on the normal network (`local/egress/egress.py`). Every box
and every service is on the internal network only, so nothing leaves except through the proxy, which allows a short list of hosts on port 443:

| Phase | Allowed hosts |
|---|---|
| agent | package registries, `.ticket-to-pr/allow-hosts`, and the agent's own API (`AGENT_HOSTS` in its file; Claude's and Codex's only through [the login relay](#the-login-relay)) |
| gate | package registries, `.ticket-to-pr/allow-hosts` |

**To allow another host**, add it to one of two files, one host a line, `.example.com` for its subdomains:

- `.ticket-to-pr/allow-hosts` in the repo: public hosts. It is read from the default branch (with a local kit, from your checkout), never from the agent's change.
- `~/.cache/ticket-to-pr/allow-hosts` on your machine: also private ones, as `host:port`, such as `host.docker.internal:8080` for a model server. Only here can
  a private address or plain HTTP be allowed.

The proxy refuses IP addresses and odd names, and logs every connection to `<run>/egress/log.jsonl`. The PR sums it up, and `ticket-to-pr doctor` lists each phase's
hosts. Behind a corporate proxy set `TP_UPSTREAM_PROXY=host:port`; a host which that proxy refuses is logged as `upstream refused`.

**Prove it on your machine:** `bash ~/.ticket-to-pr/tests/egress-live.sh`. The last line must start `0 failed`. `TP_EGRESS=off` turns the lock off, and the PR says so.
With `--agent external` only the gate is locked, because the agent works outside the box.

**What it does not stop**

- Except with Claude and Codex, the agent's own sign-in is in its box. Code the agent runs there could send it, or your code, to an allowed host that takes uploads: a
  package registry, `api.github.com` for Copilot, or the model's API. The log shows the host. Use the narrowest sign-in each agent offers.
- Before it commits and pushes, the runner looks for the agent's credentials, and any value of 12 characters or more passed in under a name ending `_KEY`,
  `_TOKEN` or `_SECRET`, in the diff, the summary and the PR text. A match stops the ticket (`fail:secret`), pushes nothing and tells you to revoke it. It finds the
  literal value only, so it catches mistakes, not an agent that encodes one.

**On Actions** the agent job has the same list, through the same proxy. The agent runs as its own user (`tp-agent`: no sudo, no docker) whose packets are dropped
unless they stay on the runner's loopback, and it cannot write to `.git`. Anything that listens on the runner's loopback is in its reach. The gate job is not
locked yet: it runs the change's tests with an open network, but with no token and no sign-in.

## The login relay

With `claude` and `codex`, the sign-in never enters the box. This is how it works for `claude`; Codex's differences are below. For each agent session the runner starts a small container
(`tp-relay-<run>`, `local/egress/relay.py`) on the box's network and gives the box a placeholder made for that
session and the relay's address (`ANTHROPIC_BASE_URL`). The relay puts the real token on `POST /v1/messages` and
`/v1/messages/count_tokens`, sends them to `api.anthropic.com` alone (certificate checked, through
`TP_UPSTREAM_PROXY` when set) and refuses everything else; it is gone before the gate runs. The box can no longer
reach `api.anthropic.com` itself (unless an allow-hosts file lists it), so code in it cannot use that host with a key of its own either. A reviewer
(`TP_REVIEW_AGENT=claude`) gets a relay of its own. The run's network log and the PR count its calls.

- **What is left:** while the session runs, code in the box can call the model through the relay, on your subscription,
  and what it sends there leaves the box, as anything the agent reads does. The relay does not read the calls: one may ask
  for the API's own web tools, which reach hosts the lock and its log do not see (so could a call with the token). It cannot take the token with it.
- **What changes for Claude Code:** with an API address of its own it does not fetch an organization's managed settings and
  limits, and it leaves out some beta features and part of its prompt caching. WebFetch leaves the choice of hosts to the network lock.
- **Codex:** the relay reads `~/.codex/auth.json` on this Mac at each ticket. A ChatGPT sign-in's access token goes on
  `POST /backend-api/codex/responses` at `chatgpt.com`, with its account id, which the box cannot choose; an API key on
  `POST /v1/responses` at `api.openai.com`. The refresh token is never used, so the access token must still last
  about a ticket (three sessions of `TP_AGENT_TIMEOUT`; it lasts 10 days): when it does not, the run, or that ticket of a batch, stops before the agent
  starts and says to run `codex login`. Codex is pointed at the relay by its own
  settings (`-c model_provider=...`). That way it has no web search tool, and without `--model` it takes its version's default model, not your account's.
  Its look-ups at start (a plugin list at `chatgpt.com`) are refused and logged; the work goes on.
- **Not yet:** `copilot` still gets its sign-in in the box, and so does the agent on Actions.
- **Off:** `TP_LOGIN_RELAY=off` in your shell puts the sign-in in the box as before; so does `TP_EGRESS=off`.
- **Prove it:** `bash tests/egress-live.sh` calls the real API through it with a made-up token.

## Services

`.ticket-to-pr/compose.yml` (from the default branch) may start what the tests need, such as a database, locked in
like the boxes. The agent is told they run and are reached by service name. Each service runs a published `image`: `build` is refused (this machine's Docker would run it
outside the lock), as is anything that reaches past a container: host namespaces, `privileged`, `cap_add`,
`devices`, `device_cgroup_rules`, `cgroup_parent`, `security_opt`, `sysctls`, `extra_hosts`, `dns`, a `logging`
driver, `container_name`, a `network_mode` other than `none`, a named or external volume or network (any volume
on this machine). A bind mount, `env_file` or secret file must be inside the repo, not the repo itself, and hold
no `.git`. The refusal names each key; `live.sh` checks the same way.

## Steps the box refuses

An agent that edits a protected file finds out only from the guard, at the cost of an attempt. So in every repo, with no setting,
the box stops two kinds of step before they run, and tells the agent what to do instead:

- **A change to a protected path**, with an edit tool or a plain command (`>`, `tee`, `sed -i`, `rm`, `mv`, `cp`, `chmod`...). The
  paths are [the guard's own](#what-the-guard-refuses-and-names). The agent may still undo one (`git checkout -- <file>`) or delete a file it added there.
- **A command that only does harm here:**

| Refused | Told instead |
|---|---|
| `git push`, with or without force | the runner publishes the work |
| `git reset --hard`; `git clean -f`, `git checkout` or `git restore` of the whole tree; `git checkout -f` | undo by file name: nothing of the ticket is committed yet |
| `rm -r` of the repository, its `.git`, the home folder or anything above them | delete by name |
| a download piped into a shell or an interpreter (`curl ... \| sh`) | the repo's package manager |

The same commands in a repository of the agent's own, such as one a test makes in a temp folder, run. `local/hook/refuse.py` holds the
list (`COMMANDS`); it reads a command as written, so a script gets past it, and the guard still decides. It covers every
session that works on the ticket, with all five agents, and on Actions with `claude`, `codex` and `copilot`. `result.tsv` has how many steps it refused (`steps_refused`).

## What the guard refuses and names

There is one guard, `local/lib/guard.sh`, for this runner and for Actions (`ticket.yml`'s gate job fetches it at
`kit-ref`, so a change to the guard reaches Actions when `v2` moves; `tests/install.sh` runs that step on refusal
cases). It reads the change before the gate runs. A refusal stops the change; here the agent gets one retry with
the guard's reasons in `.ticket-gate.log`, as for a failed gate.

**Refused: files**

- protected paths: `.github/`, `.claude/`, `.agents/` (but the run's own plan folder), `.ticket-to-pr/`, `scripts/`, `backlog/`, a top-level `AGENTS.md`, `CLAUDE.md`,
  `rules.md`, `REVIEW.md` or Makefile, and, in any folder, `engineering-standards.md`, `design-guide/`, `.golangci.yml`,
  `ruff.toml`, `mypy.ini` and ESLint's config (`PROTECTED`);
- `.gitattributes`, `.gitmodules`, symlinks and gitlinks;
- a dropped executable bit (`100755` to `100644`; this runner puts the bit back first, `keep_exec`);
- folders git takes for a bare repository (`HEAD`, `refs`, `objects` in any case, no `.git`), and a nested `.git`;
- new compiled Python files (`__pycache__`, `.pyc`; the clone's exclude list keeps out those the tests leave, `no_compiled`);
- file names with a control character, a bidi mark, a line separator, a quote or a backslash.

**Refused: tests taken out or weakened**

- a test file, or code in a test folder, deleted; a Go, Python or JS test taken out of a file the change keeps. Not when it
  moved to another changed test file by name, or was renamed (80% of its body in a new test);
- unconditional skips and focused tests, also by a module alias (`@ut.skip`), Go's `b.Skip` and a suite's `T().Skip`,
  JS's `.skip.each`;
- `importorskip` outside a new test file;
- build constraints on existing Go tests;
- an existing test made to return first;
- an existing JS test put under more conditions than it had: `if`, `else`, `switch`, `while`, `do`, a `for` or
  `describe.each`/`.for` not over a literal array, `?`, `&&`, `||`, a `describe.skipIf`/`runIf` or a `{ skip }` option, or a call
  through another name than `it`/`test`/`describe`, around it. Headers over several lines and Allman braces count; a
  condition edited in place does not;
- an existing JS test given a `ctx.skip()`, `this.skip()` or `t.skip()`;
- a test function bound in a test file to what may be a no-op (`const it = c ? global.it : () => {}`, `skip as it`), or
  assigned on `global`/`globalThis`;
- a `TestMain` that no longer runs the tests, or exits 0 after `m.Run()`.

**Refused: settings that quieten a check**

- runner settings, and pytest hooks or plugins, that drop or relabel tests;
- the Vitest or Jest settings that choose test files (`include`, `exclude`, `roots`, `testMatch`... in a vite, vitest or jest
  config or `package.json`);
- a formatter or linter ignore added for a file the change edits.

**Let through, and named on the PR** (`guard_warnings`). The files a reviewer should read go to `TP_GUARD_SHOW`, and their
diffs onto the PR:

- conditional skips in new tests or blocks;
- moved, renamed or changed test lines;
- `TestMain`, `conftest.py` and other test setup, and test helpers;
- changed expected output (golden, snapshot, test data);
- formatter and linter settings (`.prettierignore`, `[tool.ruff]` and the like);
- a lockfile changed without its manifest, or a manifest without its lockfile;
- a change to a compiled Python file the repo tracks;
- dev-tool files that run commands on a reviewer's machine;
- coding-agent settings and instructions: `.mcp.json`, a nested `AGENTS.md`, `CLAUDE.md`, `.claude/` or `.agents/`, `GEMINI.md`, `.cursor/`,
  `.cursorrules`, `opencode.json`, `.opencode/`, `.gemini/`, `.codex/`, `.pi/`, `.deepagents/`, `.zed/` (a top-level `.claude/`, `.agents/`,
  `AGENTS.md` or `CLAUDE.md` stays refused);
- Go code outside the tests that imports `testing` or sets a `test.` flag.

## Private Go modules

The container has no Git credentials. When `go env GOPRIVATE` is set on your Mac and the repo has a `go.mod` at
its root:

```text
Mac: go mod download with your sign-in     container: loads them into the     agent and gate run
(what the default branch's go.mod needs) -> the run's cache volumes        -> with GOPRIVATE set
```

A private module the agent adds fails to download, and its name never goes to a public proxy: add it on the
default branch first. Each gate run starts from a copy of what was loaded, nothing a gate wrote. A run's
volumes are its own; shared ones (`TP_AGENT_CACHE` / `TP_GATE_CACHE=shared`) are one per repo
(`tp-cache-<repo>-<hash>`, `tp-gate-cache-<repo>-<hash>`), so an agent sees no other repo's private modules.

## Tests that need keys

They never run in a ticket. After you have read a PR's diff:

```bash
security add-generic-password -s ticket-to-pr -a <NAME> -w   # save each key once
~/.ticket-to-pr/local/live.sh /path/to/repo 42               # PR #42
```

It runs `scripts/check-live.sh` on the PR's code with the keys named in `.ticket-to-pr/secrets`, and posts the result to the PR. It needs a committed kit: the
settings come from the default branch.

- **Use test keys with a spending cap.** The PR's code runs with them, on an open network.
- It gets only the PR's and the default branch's history, and a cache of its own, so no agent can leave code there that later runs with keys.

## Git and the work folder

- **The real `.git`** is kept beside the work folder, never inside what the container sees. The container gets a copy with only the default
  branch's history and tags: no other branch, stash or dropped commit, and no `user:token@` from a remote URL. The runner writes the one-line `.git`
  file again after each box, before its own git reads it.
- **The runner's own git** runs with hooks, `core.fsmonitor`, the untracked cache and submodule status off, and uses a bare repository only when
  named. Set that in yours too: `git config --global safe.bareRepository explicit`.
- **A nested `.git`**, or a folder git could take for a repository (`HEAD` with `refs`, `objects`, `commondir` or `gitdir`), is removed or refused. If it
  cannot be removed, the ticket stops, nothing is pushed and the work folder goes.
- **Another checkout's `.git`** (the gate's, a review's) waits beside the box's home (`<home>.away`) while the box runs. A run that was cut off leaves it
  there, and the next box on that checkout refuses to start.
- **Nothing the box wrote is copied back** to this machine but the change itself, a refreshed sign-in included.
- **Names are compared as a Mac's disk does** (`fold_name` in `local/lib/guard.sh`): without letter case, and with look-alikes such as U+017F (long s),
  U+212A (Kelvin sign) and the `fi` ligatures folded. So `claude.md` and `Makeﬁle` are refused. Where a check cannot run, the guard refuses.
- **On a disk that ignores case**, the box also shows `/work` at `/WORK`, read-only, so that tools which test for it get the right answer. A check for wrong-case
  imports can now fail on a Mac where it wrongly passed.
- **Temp files** go to the container's own disk (`TMPDIR=/tmp`), because git under Colima now and then cannot read an object it has just written. A gate whose log
  has that error (`loose object ... is corrupt`) runs once more by itself, and the PR says so.
