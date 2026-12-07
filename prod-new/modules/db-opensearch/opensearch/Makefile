# Targets work with no cloud account; images are pinned by digest in image.lock.
SCRIPTS ?= ../scripts
PROM := $(shell awk -F' = ' '$$1=="prometheus.image"{i=$$2} $$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print i ":" t "@" d}' observability/image.lock)

.PHONY: check-fast verify test
check-fast:
	bash $(SCRIPTS)/opensearch-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/opensearch-selftest.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/opensearch.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/opensearch.rules.test.yml

test:
	bash $(SCRIPTS)/opensearch-live.sh
