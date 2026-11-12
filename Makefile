# The one command that re-proves this repo, mirroring `make check` in kwik5-cloud.
#
#   make check      build, format, vet-free-ish, Go tests, then every lunatest spec
#
# Nothing here needs the network: the Go tests stub their HTTP, and `kwik test` runs the
# specs in-process.

.PHONY: check build test go-test specs fmt-check

check: build fmt-check go-test specs
	@echo "check: build, format, Go tests and specs all pass"

build:
	go build -o kwik ./cmd/kwik

# gofmt is the only style gate the repo enforces; a dirty list is a real defect.
fmt-check:
	@out=$$(gofmt -l host cmd test/go 2>/dev/null); \
	if [ -n "$$out" ]; then echo "gofmt needed:"; echo "$$out"; exit 1; fi
	@echo "fmt: clean"

go-test:
	go test ./...

# 484 specs, one skip (psd-tools is not installed here — a pre-existing skip, not this
# change). A failure prints the suite and the first failing assertion.
specs: build
	./kwik test test/internal/

test: check
