# Targets work with no cloud account; the image is pinned by digest in image.lock.
SCRIPTS ?= ../scripts

.PHONY: check-fast verify rules-test test test-mutants
check-fast:
	bash $(SCRIPTS)/sqlserver-check.sh

verify: check-fast rules-test
	bash $(SCRIPTS)/tests/sqlserver-selftest.sh

# promtool (from the pinned Prometheus image, observability/image.lock) checks the alert rules and runs their fire/quiet tests.
rules-test:
	docker run --rm --entrypoint /bin/sh -v "$(CURDIR)/observability/alerts:/a:ro" \
	  $$(awk -F' = ' '/^prometheus.image/{i=$$2} /^prometheus.tag/{t=$$2} /^prometheus.digest/{d=$$2} END{print i":"t"@"d}' observability/image.lock) \
	  -c 'promtool check rules /a/mssql.rules.yml && promtool test rules /a/mssql.rules.test.yml'

# Needs Docker and an explicit licence acceptance: ACCEPT_EULA=Y make test
test:
	bash $(SCRIPTS)/sqlserver-live.sh

# Manual lane, not in CI: breakages of a temp copy, each must turn the live run red (one stack at a time).
test-mutants:
	bash $(SCRIPTS)/tests/sqlserver-live-mutants.sh
