# Gate entry points. The lanes and tools are in unit.mk; a monorepo root delegates with
# `$(MAKE) -C <unit> <target>`. Every recipe runs inside the pinned Ruby image (image.lock) through
# gates/in-ruby.sh; RUBY_NATIVE=1 skips docker when already inside a Ruby 4.0 environment (CI).
SHELL := /usr/bin/env bash
UNIT_DIR := $(dir $(lastword $(MAKEFILE_LIST)))
IN := $(UNIT_DIR)gates/in-ruby.sh

.PHONY: check-fast verify preflight
.DEFAULT_GOAL := check-fast

include $(UNIT_DIR)unit.mk

# preflight is hermetic (no docker, no install, no Ruby): pins, lock, install policy, zones present.
preflight:
	bash $(UNIT_DIR)gates/unit-check.sh $(UNIT_DIR)

# check-fast is the cheap gate, the same target name the other service templates expose: install exactly
# what the lock says (frozen), then lint + format (RuboCop), the Steep type check, the zone boundary
# gate and the whole test suite (Minitest, property tests, SimpleCov line and branch floor).
# Lint, types and tests need NO network once the gems are installed (IN_RUBY_NETWORK=none).
check-fast: preflight
	$(IN) sh -c '$(INSTALL) && bundle exec rubocop && bundle exec steep check && ruby gates/boundary.rb . && $(TESTS)'
	@echo "check-fast: ok (lock, rubocop, steep strict, zone boundary, minitest + properties + coverage floor)"

# verify is the presubmit gate: check-fast, the lock is current, every test is in a lane. The dependency
# audit is its own target (it needs the advisory database; `make audit` fails closed without it).
# Mutation testing is NOT implemented (the only maintained tool is commercially licensed); the stated
# compensation is the SimpleCov line + branch floor that every test run enforces. README "Gates".
verify: check-fast lock-check test-lanes-cover
	@echo "verify: ok (check-fast, lock-check, lanes cover every test; mutation compensated by the coverage floor)"
