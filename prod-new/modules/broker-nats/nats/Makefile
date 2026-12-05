# nats unit: check-fast (hermetic, no docker), verify (pinned validators in containers),
# test (a real server + exporter in containers; proves auth, dedup, DLQ, scrape).
# The scripts live in ../scripts in the generated repo (module placement: scripts/** -> root).
SCRIPTS := $(abspath $(CURDIR)/../scripts)

.PHONY: check-fast verify test up

check-fast:
	bash $(SCRIPTS)/nats-check.sh $(abspath $(CURDIR)/..)

verify:
	bash $(SCRIPTS)/nats-verify.sh

test:
	bash $(SCRIPTS)/nats-live.sh

# `up` refuses to start on a stale auth.conf: compose mounts whatever secrets/auth.conf holds and
# gen-auth.sh never overwrites, so a render from an older auth.json would otherwise keep running.
up:
	python3 -I $(SCRIPTS)/nats-gen-conf.py fresh $(abspath $(CURDIR)/..) $${NATS_SECRETS_DIR:-secrets}/auth.conf
	docker compose up -d
