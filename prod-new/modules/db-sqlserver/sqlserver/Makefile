# Targets work with no cloud account; the image is pinned by digest in image.lock.
SCRIPTS ?= ../scripts

.PHONY: check-fast verify test test-mutants
check-fast:
	bash $(SCRIPTS)/sqlserver-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/sqlserver-selftest.sh

# Needs Docker and an explicit licence acceptance: ACCEPT_EULA=Y make test
test:
	bash $(SCRIPTS)/sqlserver-live.sh

# Manual lane, not in CI: breakages of a temp copy, each must turn the live run red (one stack at a time).
test-mutants:
	bash $(SCRIPTS)/tests/sqlserver-live-mutants.sh
