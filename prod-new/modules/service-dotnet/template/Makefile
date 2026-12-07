# Gate entry points. The lanes and tools are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned SDK image (image.lock) through
# gates/in-dotnet.sh; DOTNET_NATIVE=1 skips docker when already inside the SDK image (CI).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-dotnet.sh

.PHONY: check-fast verify verify-lanes preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# preflight is hermetic (python3 + bash, no SDK, no docker): lock files, pins, zones and manifests are
# PARSED before anything is restored or built. check-fast depends on it, and verify on check-fast.
preflight:
	$(UNIT_DIR)gates/unit-check.sh

# check-fast: restore from the lock files in locked mode, format check, build with warnings as errors,
# every unit, property, boundary and HTTP test.
check-fast: preflight restore format build test
	@echo "check-fast: ok (lock, format, build -warnaserror, unit + property + boundary + http tests)"

# verify: check-fast + the boundary lane on its own + mutation testing with a break threshold + the
# vulnerability audit (network; fails closed).
verify: check-fast verify-lanes
	@echo "verify: ok (check-fast, boundary test, stryker thresholds, vulnerable-package audit)"

# verify-lanes is verify minus check-fast: CI runs it in a job that needs check-fast, so nothing runs twice. It
# restores and builds first because the job starts on a fresh runner (the NuGet cache makes that cheap).
verify-lanes: restore build test-architecture canary mutate audit
	@echo "verify-lanes: ok"
