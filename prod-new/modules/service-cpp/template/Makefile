# Gate entry points. The tool targets are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every compiler, analyser and sanitizer runs inside a pinned image (image.lock) through
# gates/in-toolchain.sh: no network, read-only root, no capability, non-root. There is no native path: the host's
# compiler is never the gate.
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))

.PHONY: check-fast verify preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# preflight is hermetic (no docker, python3 only): pins, flags, zones and required files are PARSED before anything is built.
preflight:
	$(UNIT_DIR)gates/unit-check.sh $(UNIT_DIR)

# check-fast = preflight, then in order: the toolchain is the recorded one, the format check, the strict warnings-as-errors
# build with Clang, the whole test suite (judged by the runner's own summary line), and the architecture rule over the
# compiler's own header lists and the core's object files, with its planted-violation fixtures.
check-fast: preflight
	$(MAKE) --no-print-directory -C $(UNIT_DIR) toolchain fmt-check compile test architecture
	@echo "check-fast: ok (preflight, toolchain, clang-format, clang -Werror build, tests, architecture)"

# verify is the presubmit gate: check-fast, then the second compiler, clang-tidy, the sanitizer runs, the hardening of the
# release binary, the fuzz smoke and the SBOM. No dependency audit exists for this unit (README, "Not provided").
verify: check-fast gcc-test tidy tidy-tests asan tsan hardening fuzz sbom image
	@echo "verify: ok (check-fast, gcc -Werror build and tests, clang-tidy (src, tests, fuzz), asan+ubsan, tsan, hardening, fuzz smoke, sbom, image with the shipped binary read)"
