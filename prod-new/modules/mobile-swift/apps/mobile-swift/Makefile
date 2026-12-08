# The Linux gates of the iOS template. Every target runs in the official Swift image pinned by digest in image.lock, with no network.
# `gates` is the whole set; none of it needs Xcode, a Mac or a simulator. What it cannot prove is in README.md, "Not proven".
SWIFT := gates/in-swift.sh swift
SCRATCH := --scratch-path /build/scratch

.PHONY: build test lint check-fast verify gates
build:
	timeout 590 $(SWIFT) build $(SCRATCH) -Xswiftc -warnings-as-errors
test:
	timeout 590 $(SWIFT) test $(SCRATCH) -Xswiftc -warnings-as-errors
lint:
	timeout 110 $(SWIFT) format lint --strict --recursive Sources Tests Xcode Package.swift
# The targets the root drives (check-fast, test, verify): check-fast is the cheap pair, verify adds the tests, gates is verify.
check-fast: lint build
verify: check-fast test
gates: verify
