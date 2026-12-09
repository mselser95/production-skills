# Makefile - the Pulsar unit. Tools run in pinned containers (images from image.lock); the host needs docker + make.
#   make check-fast   static gates, seconds: pulsar-check, promtool, compose config, shellcheck
#   make test         hermetic selftest with one mutation per rule
#   make verify       check-fast + test (static + hermetic; what CI runs, well under two minutes)
#   make live         the live run (a real broker: auth, grants, retry, DLQ, metrics); minutes, explicit, never part of verify
# The module root (this directory's parent) holds pulsar/ and scripts/ in the module tree and in a generated repo.
ROOT := $(abspath ..)
CI_IMAGE ?= ps-ci:26.04
UID_GID := $(shell id -u):$(shell id -g)
ref = $(shell awk -F' *= *' -v k=$(1) '$$1==k".image"{i=$$2} $$1==k".tag"{t=$$2} $$1==k".digest"{d=$$2} END{print i":"t"@"d}' image.lock)
BOX = docker run --rm --init --cpus 1 --memory 512m --pids-limit 800 --user $(UID_GID) -e HOME=/tmp -v $(ROOT):/m:ro -w /m

.PHONY: check-fast test verify live
check-fast:
	$(BOX) $(CI_IMAGE) bash scripts/pulsar-check.sh
	docker run --rm --cpus 1 --user $(UID_GID) -v $(ROOT)/pulsar/observability/alerts:/a:ro -w /tmp --entrypoint promtool $(call ref,prometheus) check rules /a/pulsar.rules.yml
	docker run --rm --cpus 1 --user $(UID_GID) -v $(ROOT)/pulsar/observability/alerts:/a:ro -w /tmp --entrypoint promtool $(call ref,prometheus) test rules /a/pulsar.rules.test.yml
	PULSAR_PROJECT=pscheck docker compose -f compose.yml config -q
	$(BOX) $(CI_IMAGE) bash -c 'shellcheck -S warning -x scripts/*.sh pulsar/bootstrap/*.sh scripts/tests/*.sh'

test:
	$(BOX) $(CI_IMAGE) bash scripts/tests/pulsar-selftest.sh

verify: check-fast test

live:
	bash $(ROOT)/scripts/pulsar-live.sh
