# Targets: check-fast needs only bash + python3; verify adds the mutation selftest and promtool on the alert rules (Docker, the image pinned in observability/image.lock);
# test needs Docker and the pinned emulator image.
SCRIPTS ?= ../scripts
export PYTHONDONTWRITEBYTECODE = 1
PROM := $(shell awk -F' = ' '$$1=="prometheus.tag"{t=$$2} $$1=="prometheus.digest"{d=$$2} END{print "quay.io/prometheus/prometheus:" t "@" d}' observability/image.lock)
.PHONY: check-fast verify test
check-fast:
	bash $(SCRIPTS)/dynamodb-check.sh

verify: check-fast
	bash $(SCRIPTS)/tests/dynamodb-selftest.sh
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/dynamodb.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/dynamodb.rules.test.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) check rules /a/dynamodb-cloud-unverified.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --user 65534 -v "$(CURDIR)/observability/alerts:/a:ro" --entrypoint promtool $(PROM) test rules /a/dynamodb-cloud-unverified.rules.test.yml

test:
	bash $(SCRIPTS)/dynamodb-live.sh
