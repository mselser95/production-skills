# Targets work with no cloud account; images are pinned by digest in image.lock.
SCRIPTS ?= ../scripts
PROM := $(shell awk -F' = ' '$$1=="prometheus.image"{i=$$2} $$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print i ":" t "@" d}' observability/image.lock)

.PHONY: check-fast verify test test-mutants
check-fast:
	bash $(SCRIPTS)/cassandra-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/cassandra-selftest.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/cassandra.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/cassandra.rules.test.yml

test:
	bash $(SCRIPTS)/cassandra-live.sh

# Manual lane, not in CI: breakages of a temp copy, each must turn the live run red (one stack at a time).
test-mutants:
	bash $(SCRIPTS)/tests/cassandra-live-mutants.sh
