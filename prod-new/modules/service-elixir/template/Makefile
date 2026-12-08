# Gate entry points. The tool targets are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned Elixir image (image.lock) through
# gates/in-elixir.sh; ELIXIR_NATIVE=1 skips docker when already inside that image (advisory: see below).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-elixir.sh

.PHONY: check-fast verify preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# preflight is hermetic (no docker, no Elixir, python3 only): pins, locks, image, zones and required files are PARSED
# before anything is built. check-fast depends on it, and verify on check-fast.
preflight:
	$(UNIT_DIR)gates/unit-check.sh $(UNIT_DIR)

# check-fast runs every Mix step with the network CUT BY THE CONTAINER (ELIXIR_OFFLINE=1 is --network none plus
# HEX_OFFLINE=1): nothing a dependency, a macro or a test does can fetch code at run time. A cold dependency cache fails
# fast and says to run `make deps` once, online. check-fast = preflight, then in order: format check, compile with
# warnings as errors, the lock check (mix.lock agrees with mix.exs), the architecture test over compiled code, and every
# unit and property test; the test run's own summary is read (see `test`). This application's own build
# (_build/*/lib/service) is removed first, so a re-run compiles from sources; the compiled dependencies stay (CI caches them).
check-fast: preflight
	@if [ -n "$$ELIXIR_NATIVE" ]; then echo "check-fast: ADVISORY: ELIXIR_NATIVE=1 runs the tests as the gate's own user with the network up; this result does not count" >&2; if [ "$$CI" = true ]; then echo "check-fast: ELIXIR_NATIVE=1 is refused under CI=true" >&2; exit 1; fi; fi
	@if [ ! -d "$(UNIT_DIR).mix-home/hex" ] || [ ! -d "$(UNIT_DIR)deps" ]; then echo "check-fast: the dependency cache is cold: run 'make deps' once (online) so the checks can run offline" >&2; exit 1; fi
	rm -rf $(UNIT_DIR)_build/*/lib/service
	$(MAKE) --no-print-directory -C $(UNIT_DIR) fmt-check compile lock-check architecture test
	@echo "check-fast: ok (preflight, mix format, compile with warnings as errors, lock check, architecture, exunit + stream_data)"

# verify is the presubmit gate: check-fast, the SBOM and the dependency audit (network; fails closed).
# Neither coverage nor a mutation score is claimed (README, "Not done in this module").
verify: check-fast sbom audit
	@echo "verify: ok (check-fast, sbom, osv-scanner audit)"
