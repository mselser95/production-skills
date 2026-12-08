# redis/Makefile - the cache unit's gates. No cloud account; the only network use is pulling
# the pinned images (redis/image.lock, redis/observability/image.lock).
#   make check-fast   static invariants, hermetic, seconds, no docker
#   make verify       check-fast + promtool check/test rules, in the pinned prometheus container (compose config is proven by `make test`)
#   make test-guards  the LIVE proof of the guarded operations and the app role's denials (about a minute)
#   make test         the LIVE proof (starts Valkey + exporter with TEST secrets, prints PASS/FAIL)
SHELL := /bin/bash
HERE  := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
SCRIPTS := $(abspath $(HERE)/../scripts)
LOCK  := $(HERE)observability/image.lock
PROM  := $(shell grep -E '^prometheus\.image *=' $(LOCK) | sed 's/^[^=]*= *//'):$(shell grep -E '^prometheus\.tag *=' $(LOCK) | sed 's/^[^=]*= *//')@$(shell grep -E '^prometheus\.digest *=' $(LOCK) | sed 's/^[^=]*= *//')
PROMRUN := timeout 60 docker run --rm --init --cpus 1 --memory 512m --pids-limit 800 --user 65534 --entrypoint promtool -v $(HERE)observability/alerts:/r:ro $(PROM)

# the selftest-only section selector must never leak into a real gate
unexport CACHE_CHECK_ONLY
.PHONY: check-fast verify test test-guards
check-fast:
	@bash $(SCRIPTS)/cache-check.sh $(abspath $(HERE)/..)

verify: check-fast
	@$(PROMRUN) check rules /r/redis.rules.yml
	@$(PROMRUN) test rules /r/redis.rules.test.yml
	@$(PROMRUN) check rules /r/streams.rules.yml
	@$(PROMRUN) test rules /r/streams.rules.test.yml

test:
	@bash $(SCRIPTS)/cache-live.sh

test-guards:
	@bash $(SCRIPTS)/cache-guards-live.sh
