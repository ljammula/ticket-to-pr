# Format and vet.
check:
	@test -z "$$(gofmt -s -l .)" || { gofmt -s -l .; echo "not gofmt -s clean"; exit 1; }
	go vet ./...

test:
	go test -race ./...
	sh tests/smoke.sh
