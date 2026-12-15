.PHONY: check test verify

# The everyday targets live in mk/, as in many Go repos.
include mk/*.mk

# Integration tests: need Docker, so not part of the gate.
verify:
	docker compose up -d
	go test -tags integration ./...
