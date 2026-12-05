# memcached unit Makefile: check-fast (hermetic, no docker), verify (real validators in pinned containers),
# test (live container round trip). Tools run in pinned images; nothing is assumed on the host except docker.
SHELL := /bin/bash
HERE := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT := $(abspath $(HERE)/..)
PS_CI ?= ps-ci:26.04
PROM := $(shell sed -n 's/^prometheus.image = //p' $(HERE)/observability/image.lock):$(shell sed -n 's/^prometheus.tag = //p' $(HERE)/observability/image.lock)@$(shell sed -n 's/^prometheus.digest = //p' $(HERE)/observability/image.lock)

.PHONY: check-fast verify test
check-fast:
	docker run --rm --init --cpus 1 --pids-limit 800 -u 1000 -v $(ROOT):/w:ro -w /w $(PS_CI) bash scripts/cache-memcached-check.sh
verify: check-fast
	docker compose -f $(HERE)/compose.yml config -q
	MC_TLS_DIR=/nonexistent docker compose -f $(HERE)/compose.yml -f $(HERE)/compose.tls.yml -f $(HERE)/compose.observability.yml -f $(HERE)/compose.observability.tls.yml config -q
	docker run --rm --init --cpus 1 --pids-limit 800 --entrypoint promtool -v $(HERE)/observability/alerts:/a:ro $(PROM) check rules /a/memcached.rules.yml
	docker run --rm --init --cpus 1 --pids-limit 800 --entrypoint promtool -v $(HERE)/observability/alerts:/a:ro $(PROM) test rules /a/memcached.rules.test.yml
test:
	bash $(ROOT)/scripts/cache-memcached-live.sh
