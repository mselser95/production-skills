# Gate entry points. The lanes and tools are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned Node image (image.lock) through
# gates/in-node.sh; NODE_NATIVE=1 skips docker when already inside a Node 26 environment (CI).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-node.sh

.PHONY: check-fast verify preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# check-fast is the cheap gate, the same target name the other service templates expose: install
# exactly what the lock says, then lint (ESLint strict-type-checked), format check, the TypeScript 7
# type gate, the architecture rules and the whole test suite.
# preflight is hermetic (no docker, no install): pins, install policy and repo-derived values are checked
# BEFORE anything is installed or run. check-fast depends on it, and verify on check-fast.
preflight:
	$(UNIT_DIR)gates/unit-check.sh

check-fast: preflight
	$(IN) sh -c 'pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile --reporter=silent && pnpm run check'
	@echo "check-fast: ok (lock, eslint, prettier, tsc, dependency-cruiser, vitest)"

# verify is the presubmit gate: check-fast, lock consistency (the lock is current and the Dockerfile
# installs from it), every test file in a lane, native type-stripping load of every source file, and
# the dependency audit (network; fails closed). Coverage thresholds and mutation testing are NOT
# implemented; README "Gates" lists what is and is not gated.
verify: check-fast lock-check test-lanes-cover native-run audit
	@echo "verify: ok (check-fast, lock-check, lanes cover every test, native type stripping, osv-scanner audit)"
