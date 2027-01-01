# Example: Go, with a Makefile

A tiny Go repo for testing the kit: `tests/examples.sh` installs the kit into a copy of it and
runs the gate. It has the shape the kit must handle:

- a `Makefile` with `verify`, which includes `mk/go.mk` with `check` and `test`: the gate should
  run `check test`, and not `verify`, which needs Docker
- a pull request template in `.github/`
- docs in `doc/`, not `docs/`
- a rules file by topic, `.agents/rules/errors.md`, that installation must preserve and the runner must read

No third-party dependencies: govulncheck only reports advisories for code the example calls.
- a shell smoke test under `tests/` alongside Go tests
