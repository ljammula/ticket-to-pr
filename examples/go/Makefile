.PHONY: check test verify

# Format and vet.
check:
	@test -z "$$(gofmt -s -l .)" || { gofmt -s -l .; echo "not gofmt -s clean"; exit 1; }
	go vet ./...

test:
	go test -race ./...

# Integration tests: need Docker, so not part of the gate.
verify:
	docker compose up -d
	go test -tags integration ./...
