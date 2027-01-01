# Example: Python, no Makefile

A tiny Python repo for testing the kit: `tests/examples.sh` installs the kit into a copy of it and
runs the gate. It has the plain shape:

- no `Makefile`, so the gate is the kit's own (`stacks/python/check.sh`: ruff, pytest, pip-audit)
- no pull request template, so PRs use the runner's own layout
- root `rules.md` and `REVIEW.md` with lessons that installation must preserve
- a check of its own, `scripts/check-repo.sh`, which the gate runs as a step
- no docs folder, so the standards go in `docs/`

No third-party dependencies (pytest comes from the gate).
