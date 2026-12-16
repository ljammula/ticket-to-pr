# The gate ticket-to-pr runs on itself (scripts/check.sh calls `make check`); CI runs the same tests.
.PHONY: check
check:
	bash -n get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh stacks/*/check.sh tests/*.sh
	shellcheck -x get.sh install.sh local/*.sh local/lib/*.sh local/agents/*.sh stacks/*/check.sh tests/*.sh
	bash tests/local.sh
	bash tests/install.sh
