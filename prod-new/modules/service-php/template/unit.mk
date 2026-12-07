# unit.mk -- this unit's lane and tool targets: preflight, install, lock-check, fmt, fmt-check, stan,
# boundaries, test, architecture, mutation, audit, image. The entry points production.yaml names,
# `check-fast` and `verify`, are in the Makefile that includes this file. A monorepo root delegates with
# `$(MAKE) -C <unit> <target>`; the names match the other service templates (check-fast, verify, test,
# architecture).
#
# make stops at the first failing line; each target prints ONE final line `<target>: ok`. No recipe line
# starts with `-` or ends in `|| true` (scripts/service-php-check.sh refuses both).
.PHONY: preflight install lock-check fmt fmt-check stan boundaries test test-unit test-contract \
        test-architecture architecture mutation audit image
.NOTPARALLEL:

# Hermetic (bash + python3): structure, pins and policy are checked BEFORE anything is installed.
preflight:
	$(UNIT_DIR)gates/unit-check.sh
	@echo "preflight: ok"

# Exactly what the lock says; a stale lock is an error, never a re-resolve. Scripts are off: no plugin or
# post-install hook runs (the plugin allowlist in composer.json is empty).
install:
	$(IN) composer install --no-interaction --no-progress --no-scripts --prefer-dist
	@echo "install: ok"

lock-check:
	$(IN) composer validate --strict
	@echo "lock-check: ok"

fmt:
	$(IN) composer run-script --no-interaction fmt

fmt-check:
	$(IN) composer run-script --no-interaction fmt:check
	@echo "fmt-check: ok"

stan:
	$(IN) composer run-script --no-interaction stan
	@echo "stan: ok (phpstan level max)"

boundaries:
	$(IN) composer run-script --no-interaction boundaries
	@echo "boundaries: ok (deptrac)"

test:
	$(IN) composer run-script --no-interaction test
	@echo "test: ok"

test-unit:
	$(IN) vendor/bin/phpunit --configuration phpunit.xml.dist --testsuite unit
	@echo "test-unit: ok"

test-contract:
	$(IN) vendor/bin/phpunit --configuration phpunit.xml.dist --testsuite contract
	@echo "test-contract: ok"

test-architecture:
	$(IN) vendor/bin/phpunit --configuration phpunit.xml.dist --testsuite architecture
	@echo "test-architecture: ok"

architecture: test-architecture boundaries

mutation:
	$(IN) composer run-script --no-interaction mutation
	@echo "mutation: ok"

# Advisory audit of the LOCKED set; needs the network, so it is part of `verify` and CI only, and it FAILS
# CLOSED when the advisory service cannot be reached.
audit:
	$(IN) composer audit --locked --abandoned=fail
	@echo "audit: ok"

# The runtime image builds from the lock and runs as a non-root user.
image:
	$(UNIT_DIR)gates/image.sh
	@echo "image: ok"
