# Targets work with no cloud account; images are pinned by digest in image.lock.
SCRIPTS ?= ../scripts
PROM := $(shell awk -F' = ' '$$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print "quay.io/prometheus/prometheus:" t "@" d}' observability/image.lock)

.PHONY: check-fast verify test lint-migrations
check-fast:
	bash $(SCRIPTS)/mongo-check.sh

# A service points MIGRATIONS at its own directory and DECLARED at its declarative index list (and must not add --allow-empty).
MIGRATIONS ?= migrations
DECLARED ?= indexes/items.json
lint-migrations:
	python3 -B -I $(SCRIPTS)/mongo_migration_lint.py --declared $(DECLARED) $(MIGRATIONS)

verify: check-fast lint-migrations
	bash $(SCRIPTS)/tests/mongo-selftest-core.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/mongo.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/mongo.rules.test.yml

test:
	bash $(SCRIPTS)/mongo-live.sh
