# Targets work with no cloud account; images are pinned by digest in image.lock.
SCRIPTS ?= ../scripts
PROM := $(shell awk -F' = ' '$$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print "quay.io/prometheus/prometheus:" t "@" d}' observability/image.lock)

.PHONY: check-fast verify test
check-fast:
	bash $(SCRIPTS)/mongo-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/mongo-selftest.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/mongo.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/mongo.rules.test.yml

test:
	bash $(SCRIPTS)/mongo-live.sh
