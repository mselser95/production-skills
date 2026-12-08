# Targets work with no cloud account; images are pinned by digest in image.lock.
SCRIPTS ?= ../scripts
PROM := $(shell awk -F' = ' '$$1=="prometheus.image"{i=$$2} $$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print i ":" t "@" d}' observability/image.lock)

.PHONY: check-fast verify test test-mutants lint-migrations
check-fast:
	bash $(SCRIPTS)/mysql-check.sh

# A service points MIGRATIONS at its own directory (and must not add --allow-empty); this module's own sample is clean.
MIGRATIONS ?= migrations
lint-migrations:
	python3 -B -I $(SCRIPTS)/mysql_migration_lint.py --server-config=conf/10-hardening.cnf $(MIGRATIONS)

verify: check-fast lint-migrations
	bash $(SCRIPTS)/tests/mysql-selftest.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/mysql.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/mysql.rules.test.yml

test:
	bash $(SCRIPTS)/mysql-live.sh

# Manual lane, not in CI: five breakages of a temp copy, each must turn the live run red (about 5 minutes, one stack at a time).
test-mutants:
	bash $(SCRIPTS)/tests/mysql-live-mutants.sh
