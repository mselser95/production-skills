# unit.mk -- this unit's lane and tool targets: lint, typecheck, test, boundary, lock-check, audit.
# The entry points production.yaml's consumers use (`check-fast`, `verify`, `test`) are in the Makefile
# that includes this file. Each target prints ONE final line `<target>: ok`, which a failing target never
# prints. No recipe line starts with `-` or ends in `|| true`.
.PHONY: lint typecheck test boundary lock-check test-lanes-cover audit audit-update live
.NOTPARALLEL:

# `bundle check` first: with every gem already installed (a warm cache, or --network none) nothing is fetched.
INSTALL := bundle check >/dev/null 2>&1 || bundle install --jobs 2 --quiet
TESTS := bundle exec ruby -Ilib -Itest gates/run_tests.rb

lint:
	$(IN) sh -c '$(INSTALL) && bundle exec rubocop'
	@echo "lint: ok"

typecheck:
	$(IN) sh -c '$(INSTALL) && bundle exec steep check'
	@echo "typecheck: ok (steep strict)"

test:
	$(IN) sh -c '$(INSTALL) && $(TESTS)'
	@echo "test: ok"

# Zone boundary: Ripper parses every file under lib/svc, no gems needed.
boundary:
	$(IN) ruby gates/boundary.rb .
	@echo "boundary: ok"

# The lock is current: a frozen install fails on any drift between Gemfile and Gemfile.lock (Bundler
# never re-resolves in frozen mode) and the Dockerfile must install in frozen mode too.
lock-check:
	$(IN) sh -c '$(INSTALL) && bundle check'
	@grep -q 'BUNDLE_FROZEN=true' $(UNIT_DIR)Dockerfile
	@echo "lock-check: ok"

# Every test file sits in a lane directory (test/unit, test/contract, test/architecture).
test-lanes-cover:
	@stray="$$(find $(UNIT_DIR)test -name '*.rb' ! -path '*/unit/*' ! -path '*/contract/*' ! -path '*/architecture/*' ! -path '*/support/*' ! -name test_helper.rb)"; \
	  if [ -n "$$stray" ]; then echo "test files outside the lanes: $$stray" >&2; exit 1; fi
	@echo "test-lanes-cover: ok"

# Dependency audit with bundler-audit. The advisory database is a git checkout of ruby-advisory-db kept in
# IN_RUBY_ADVISORY (default .advisory-db, never committed). `audit` is OFFLINE (--no-update) and fails closed
# when the database is missing; `audit-update` refreshes it (network). CI runs `make audit-update audit`.
IN_RUBY_ADVISORY ?= $(abspath $(UNIT_DIR))/.advisory-db
audit:
	IN_RUBY_ADVISORY=$(IN_RUBY_ADVISORY) $(IN) sh -c '$(INSTALL) && bundle exec bundle-audit check --no-update --database "$$ADVISORY_DB"'
	@echo "audit: ok"

audit-update:
	IN_RUBY_ADVISORY=$(IN_RUBY_ADVISORY) $(IN) sh -c '$(INSTALL) && bundle exec bundle-audit update "$$ADVISORY_DB"'
	@echo "audit-update: ok"

# A real process and socket in the built image: health, readiness, a write, metrics, SIGTERM drain.
live:
	bash $(UNIT_DIR)gates/live.sh
	@echo "live: ok"
