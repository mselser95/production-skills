# unit.mk -- this unit's lane and tool targets. The entry points production.yaml names (`check-fast`,
# `verify`, `test`) are in the Makefile that includes this file. Each target prints ONE final line
# `<target>: ok`, which a failing target never prints. No recipe line starts with `-` or ends in `|| true`.
.PHONY: fmt lint test architecture mutation sbom audit lock-write offline-test image deps
.NOTPARALLEL:

GRADLE := ./gradlew --no-daemon --console=plain

# The ONLY online step before check-fast: fills the Gradle home with every locked, checksum-verified dependency the check
# needs (compile, Error Prone, Spotless, and the test runtime classpath through the pinned rule classes). It runs no
# contributor test. check-fast then runs --offline.
deps:
	$(IN) $(GRADLE) spotlessCheck compileJava compileTestJava architectureTest
	@echo "deps: ok"

lint:
	$(IN) $(GRADLE) spotlessCheck compileJava compileTestJava
	@echo "lint: ok"

fmt:
	$(IN) $(GRADLE) spotlessApply
	@echo "fmt: ok"

test:
	$(IN) $(GRADLE) test
	@echo "test: ok"

architecture:
	$(IN) $(GRADLE) architectureTest
	@echo "architecture: ok"

# PIT on core and orchestration; the build fails below mutationThreshold (build.gradle.kts).
mutation:
	$(IN) $(GRADLE) pitest
	@echo "mutation: ok"

sbom:
	$(IN) $(GRADLE) cyclonedxBom
	@echo "sbom: ok"

# Re-resolve and rewrite the locks and the checksum metadata. The ONLY target allowed to change them;
# review the diff like code. Needs the network.
lock-write:
	$(IN) $(GRADLE) --write-locks --write-verification-metadata sha256 spotlessCheck compileJava compileTestJava test architectureTest pitest cyclonedxBom
	@echo "lock-write: ok"

# Offline proof: with the dependencies already cached from the locks, the whole check runs with no
# network at all (docker --network none, gradle --offline).
offline-test:
	GRADLE_OFFLINE=1 $(IN) $(GRADLE) --offline spotlessCheck test architectureTest
	@echo "offline-test: ok"

# The dependency audit: osv-scanner reads the locks AND a list generated from the checksum file (network; fails closed).
# Tool classpaths (the formatter) cannot be locked but are checksum-verified, so the list of their JAR components is
# generated from gradle/verification-metadata.xml under build/ (never committed) and scanned in the same run.
audit:
	mkdir -p $(UNIT_DIR)build/audit
	python3 -E -s $(UNIT_DIR)gates/audit-components.py $(UNIT_DIR)gradle/verification-metadata.xml $(UNIT_DIR)build/audit/gradle.lockfile
	docker run --rm --cpus 1 --memory 1g -v "$(abspath $(UNIT_DIR)):/src:ro" "$$(sed -n 's/^OSV_IMAGE=//p' $(UNIT_DIR)image.lock)" scan source --lockfile=/src/gradle.lockfile --lockfile=/src/buildscript-gradle.lockfile --lockfile=/src/build/audit/gradle.lockfile
	@echo "audit: ok"

image:
	docker build --build-arg JDK_IMAGE="$$(sed -n 's/^JDK_IMAGE=//p' $(UNIT_DIR)image.lock)" --build-arg RUNTIME_IMAGE="$$(sed -n 's/^RUNTIME_IMAGE=//p' $(UNIT_DIR)image.lock)" -t <SERVICE>:dev $(UNIT_DIR)
	@echo "image: ok"
