# Example: Go, with a Makefile

A tiny Go repo for testing the kit: `tests/examples.sh` installs the kit into a copy of it and
runs the gate. It has the shape the kit must handle:

- a `Makefile` with `check`, `test` and `verify` (the gate should run `check test`; `verify` needs
  Docker, so it should not)
- a pull request template in `.github/`
- docs in `doc/`, not `docs/`

No third-party dependencies, so the gate's audit only covers the Go standard library.
