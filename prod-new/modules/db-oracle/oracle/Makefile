# Targets work with no cloud account; the images are pinned by digest in image.lock and observability/image.lock.
SCRIPTS ?= ../scripts

.PHONY: check-fast verify rules-test test
check-fast:
	bash $(SCRIPTS)/oracle-check.sh

verify: check-fast rules-test
	bash $(SCRIPTS)/tests/oracle-selftest.sh

# promtool (from the pinned Prometheus image, observability/image.lock) checks the alert rules and runs their fire/quiet tests.
rules-test:
	docker run --rm --entrypoint /bin/sh -v "$(CURDIR)/observability/alerts:/a:ro" \
	  $$(awk -F' = ' '/^prometheus.image/{i=$$2} /^prometheus.tag/{t=$$2} /^prometheus.digest/{d=$$2} END{print i":"t"@"d}' observability/image.lock) \
	  -c 'promtool check rules /a/oracle.rules.yml && promtool test rules /a/oracle.rules.test.yml'

# The live lane: opt-in, NEVER in CI and never a prerequisite of check-fast or verify. It pulls Oracle Database Free (several GB) under the
# Oracle Free Use Terms and Conditions (README, Licence) and runs for 15 to 30 minutes: ORACLE_LIVE=1 make test
test:
	bash $(SCRIPTS)/oracle-live.sh
