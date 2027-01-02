# The gate ticket-to-pr runs on itself (scripts/check.sh calls `make check`); CI's Lint runs the same.
.PHONY: check syntax lint
# Every shell script git knows or would add, so that a new one is never left out.
SCRIPTS = $(wildcard $(shell git ls-files -co --exclude-standard '*.sh'))

check: syntax lint
	bash tests/local.sh
	bash tests/install.sh
	bash tests/run-minors.sh
	python3 tests/docs.py
	bash tests/gates.sh
	bash tests/prove.sh
	bash tests/memory.sh
	bash tests/learncheck.sh
	bash tests/stacks.sh
	bash tests/eval.sh
	python3 tests/egress.py
	python3 tests/relay.py
	python3 tests/bestof.py
	python3 tests/unasked.py
	python3 tests/skills.py
	python3 tests/edit_check.py
	python3 tests/refuse.py
	bash tests/editcheck.sh
	bash tests/explore.sh
	python3 tests/inject.py
	bash scripts/claim/test.sh

# One bash -n a script: given several, bash parses the first and takes the rest as its arguments.
syntax:
	@test -n "$(SCRIPTS)" || { echo "no scripts found: is this a git checkout?"; exit 1; }
	@for f in $(SCRIPTS); do bash -n "$$f" || exit 1; done

lint:
	shellcheck -x $(SCRIPTS)
