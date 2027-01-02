---
name: verify
description: Verify a change to this kit before committing it or calling it done. Picks the checks by what the diff touches (scripts, workflows, gates, install, runner, docs) and says what evidence to report.
---

# Verify a change

Look at what changed (`git status --short` and `git diff --name-only origin/main`), then run
every row that applies.

| Change | Run | Costs |
|---|---|---|
| Any script or test, while working | `bash -n` and the test file that covers it (for example `bash tests/install.sh`) | Free |
| Once, before the PR is ready | `make check` (syntax, shellcheck and every offline test; takes several minutes) | Free |
| `.github/workflows/` or `template/.github/workflows/` | `actionlint .github/workflows/*.yml template/.github/workflows/*.yml` | Free |
| `install.sh`, `stacks/`, `template/` or how the runner reads a repo | `bash tests/examples.sh` (needs go and uv) | Free |
| What an agent is told or started with (`local/agents/`, `local/lib/skills.py`) | `bash tests/agents-live.sh` | Needs docker and the image; no model |
| The network lock (`local/egress/`, `local/lib/egress.sh`) | `bash tests/egress-live.sh` | Needs docker and the image |
| Runner or workflow behaviour that only a real run shows | the sandbox runs in `AGENTS.md`, "Check a change" | Uses model tokens: ask the owner first |
| Docs only (`*.md`), an option or a setting | `python3 tests/docs.py` (links, options, settings); read the changed text | Free |
| `AGENTS.md` | `bash tests/run-minors.sh` (its size limit) | Free |

The scripts run under a Mac's bash 3.2, so a pass on Linux alone does not cover it. Report each
command and its result, and name anything not run and why. Everything here is public: no machine
names, home paths or personal details in a commit or PR.
