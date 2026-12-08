# Gate entry points. The tool targets are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned JDK image (image.lock) through
# gates/in-jdk.sh; JAVA_NATIVE=1 skips docker when already inside a JDK 25 environment (CI).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-jdk.sh

.PHONY: check-fast verify preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# preflight is hermetic (no docker, no JDK): pins, locks, image, zones and required files are PARSED
# before anything is built. check-fast depends on it, and verify on check-fast.
preflight:
	$(UNIT_DIR)gates/unit-check.sh

# check-fast runs Gradle --offline in BOTH invocations, and gates/in-jdk.sh cuts the container's network for both (GRADLE_OFFLINE=1, and
# IN_JDK_RO=1 implies it): the flag is a convenience, the isolation is the container's (nothing a build script or a test does can fetch code at run time); a cold
# dependency cache fails fast and says to run `make deps` once, online.
# check-fast = `make preflight` (hermetic, seconds) + the Gradle part (cold 579 s measured, warm in the README). build/ and
# .gradle/ (the project's outputs and caches, not the Gradle HOME) are removed first, so a local re-run starts from sources. The verdict is NOT read from files the test JVM can write: before the run the gate and
# the expected test set (parsed from the sources) are copied to a directory outside the unit; once Gradle exits 0
# that COPY compares the runner's XML with the expected set, class by class, and refuses skipped, aborted, extra
# or missing tests. ORDER: the first Gradle invocation compiles and runs ONLY the pinned rule classes
# (architectureTest: TestPurity judges the compiled test bytecode before any contributor test has run) on the real
# Gradle home; its XML is copied into the snapshot directory (outside the unit). The second invocation runs the
# contributor tests (`test`) with the unit mounted READ-ONLY (build/ and .gradle/ writable) and a throwaway Gradle home
# (IN_JDK_RO=1), and its XML is copied out too. The verdict reads only those copies, so a test of the later task cannot rewrite what an
# earlier one reported; the verdict reads only those copies. Last, a CANARY: the unit is copied outside the tree, one fixed behaviour-changing edit is applied
# to the core there, and the same test task must FAIL on it: a suite that stays green cannot fail (hollow, or forging).
# The canary costs one more compile and test run (measured in README).
# Gradle part: format check (Spotless / google-java-format), compile with Error Prone + NullAway at
# error level, every unit and property test, and the architecture test.
check-fast: preflight
	@if [ -n "$$JAVA_NATIVE" ]; then echo "check-fast: ADVISORY: JAVA_NATIVE=1 runs the tests as the gate's own user, so a test could forge the verdict; this result does not count" >&2; if [ "$$CI" = true ]; then echo "check-fast: refused under CI=true in native mode (run it in the container)" >&2; exit 1; fi; fi
	@gh="$${GRADLE_HOME_DIR:-$(UNIT_DIR).gradle-home}"; if [ ! -d "$$gh/caches/modules-2/files-2.1" ]; then echo "check-fast: the Gradle dependency cache is cold ($$gh): run 'make deps' once (online) so check-fast can run --offline" >&2; exit 1; fi
	rm -rf $(UNIT_DIR)build $(UNIT_DIR).gradle
	snap="$$(mktemp -d)" && $(UNIT_DIR)gates/unit-check.sh --snapshot "$$snap" && { \
	  mkdir -p "$$snap/results"; \
	  GRADLE_OFFLINE=1 $(IN) ./gradlew --no-daemon --offline --console=plain spotlessCheck architectureTest; rc=$$?; \
	  if [ $$rc -eq 0 ]; then cp -R $(UNIT_DIR)build/test-results/architectureTest "$$snap/results/architectureTest"; rc=$$?; fi; \
	  if [ $$rc -eq 0 ]; then IN_JDK_RO=1 GRADLE_OFFLINE=1 $(IN) ./gradlew --no-daemon --offline --console=plain test; rc=$$?; fi; \
	  if [ $$rc -eq 0 ]; then cp -R $(UNIT_DIR)build/test-results/test "$$snap/results/test"; rc=$$?; fi; \
	  if [ $$rc -eq 0 ]; then "$$snap/unit-check.sh" --test-reports --expected "$$snap/expected.txt" --results "$$snap/results" $(UNIT_DIR); rc=$$?; fi; \
	  if [ $$rc -eq 0 ]; then "$$snap/unit-check.sh" --canary "$$snap" $(UNIT_DIR); rc=$$?; fi; \
	  rm -rf "$$snap"; exit $$rc; }
	@echo "check-fast: ok (preflight, spotless, error prone + nullaway, junit + jqwik, archunit, runner totals)"

# verify is the presubmit gate: check-fast, the PIT mutation threshold, the SBOM and the dependency
# audit (network; fails closed). Coverage is not claimed; the mutation score on core and orchestration is.
verify: check-fast mutation sbom audit
	@echo "verify: ok (check-fast, pit mutation threshold, sbom, osv-scanner audit)"
