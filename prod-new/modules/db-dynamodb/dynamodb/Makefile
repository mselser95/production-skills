# Targets: check-fast needs only bash + python3; verify adds the mutation selftest; test needs Docker and the pinned emulator image.
SCRIPTS ?= ../scripts
export PYTHONDONTWRITEBYTECODE = 1
.PHONY: check-fast verify test
check-fast:
	bash $(SCRIPTS)/dynamodb-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/dynamodb-selftest.sh

test:
	bash $(SCRIPTS)/dynamodb-live.sh
