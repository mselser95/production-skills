# Gate entry points. The lanes and tools are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned PHP image (image.lock) through
# gates/in-php.sh; PHP_NATIVE=1 skips docker when already inside an equivalent environment (CI).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-php.sh

.PHONY: check-fast verify
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# check-fast is the cheap gate, the same target name the other service templates expose: the hermetic
# structure check (no docker, no install), install exactly what composer.lock says, lock consistency,
# the format check, static analysis at level max, the zone boundaries and the unit, property, contract and
# architecture tests.
check-fast: preflight install lock-check fmt-check stan boundaries test
	@echo "check-fast: ok (preflight, install from lock, composer validate --strict, php-cs-fixer, phpstan max, deptrac, phpunit)"

# verify is the presubmit gate: check-fast, the mutation threshold (Infection: MSI 80, covered MSI 85),
# the dependency audit (network; fails closed) and the runtime image (builds, runs non-root).
verify: check-fast mutation audit image
	@echo "verify: ok (check-fast, infection, composer audit, runtime image)"
