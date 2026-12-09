# Makefile - the Kafka unit. Every tool runs in a pinned container (images from image.lock); the host needs docker + make.
#   make check-fast   static gates, seconds: kafka-check, topics-as-code, promtool, buf, compose config, shellcheck
#   make test         hermetic selftests with one mutation per rule
#   make verify       check-fast + test (static + hermetic; what CI runs, well under two minutes)
#   make live         the live run (a real broker, SCRAM, ACLs, exporters); minutes, explicit, never part of verify
# The module root (this directory's parent) holds kafka/ and scripts/ in the module tree and in a generated repo.
ROOT := $(abspath ..)
CI_IMAGE ?= ps-ci:26.04
UID_GID := $(shell id -u):$(shell id -g)
ref = $(shell awk -F' *= *' -v k=$(1) '$$1==k".image"{i=$$2} $$1==k".tag"{t=$$2} $$1==k".digest"{d=$$2} END{print i":"t"@"d}' image.lock)
BOX = docker run --rm --init --cpus 1 --memory 512m --pids-limit 800 --user $(UID_GID) -v $(ROOT):/m:ro -w /m
PROMTOOL = $(BOX) --entrypoint promtool $(call ref,prometheus)
BUF = docker run --rm --init --cpus 1 --memory 512m --pids-limit 800 --user $(UID_GID) -e HOME=/tmp --tmpfs /tmp -v $(ROOT)/kafka/schemas:/w:ro -w /w $(call ref,buf)

.PHONY: check-fast test verify live
check-fast:
	$(BOX) $(CI_IMAGE) bash scripts/kafka-check.sh
	bash $(ROOT)/scripts/kafka-py.sh check kafka/topics/topics.yaml --schemas kafka/schemas --base kafka/topics/topics.lock
	$(PROMTOOL) check rules kafka/observability/alerts/kafka.rules.yml
	$(PROMTOOL) test rules kafka/observability/alerts/kafka.rules.test.yml
	$(BUF) lint
	$(BUF) format -d --exit-code
	KAFKA_EXPORTER_PASSWORD=x docker compose -f compose.yml -f compose.observability.yml config -q
	$(BOX) $(CI_IMAGE) bash -c 'shellcheck -x -e SC2015,SC2016,SC2295 scripts/*.sh kafka/bootstrap/*.sh scripts/tests/*.sh'

test:
	$(BOX) $(CI_IMAGE) bash scripts/tests/kafka-check-selftest.sh

verify: check-fast test

live:
	bash $(ROOT)/scripts/kafka-live.sh
