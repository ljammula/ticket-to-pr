# The gate ticket-to-pr runs on itself (scripts/check.sh calls `make check`); CI's Lint runs the same.
.PHONY: check
check:
	bash -n get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh eval/*.sh stacks/*/check.sh tests/*.sh
	shellcheck -x get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh eval/*.sh stacks/*/check.sh tests/*.sh
	bash tests/local.sh
	bash tests/install.sh
	bash tests/run-minors.sh
	bash tests/gates.sh
	bash tests/memory.sh
	bash tests/stacks.sh
	bash tests/eval.sh
	python3 tests/egress.py
	python3 tests/bestof.py
