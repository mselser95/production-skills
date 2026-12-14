# Targets work with no cloud account and no database server: SQLite is in the python3 standard library.
SCRIPTS ?= ../scripts
export PYTHONDONTWRITEBYTECODE = 1
PROM := $(shell awk -F' = ' '$$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print "quay.io/prometheus/prometheus:" t "@" d}' image.lock)

.PHONY: check-fast verify test
check-fast:
	bash $(SCRIPTS)/sqlite-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/sqlite-selftest-core.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/sqlite.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/sqlite.rules.test.yml

test:
	bash $(SCRIPTS)/sqlite-live.sh
