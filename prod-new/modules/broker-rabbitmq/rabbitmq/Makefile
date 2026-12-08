# rabbitmq unit: check-fast (hermetic, no docker), verify (pinned validators in containers),
# test (a real broker in containers; proves TLS, least privilege, confirms, DLQ, alarms, scrape).
# The scripts live in ../scripts in the generated repo (module placement: scripts/** -> root).
SCRIPTS := $(abspath $(CURDIR)/../scripts)

.PHONY: check-fast verify test up

check-fast:
	bash $(SCRIPTS)/rabbitmq-check.sh $(abspath $(CURDIR)/..)

verify:
	bash $(SCRIPTS)/rabbitmq-verify.sh

# runs the live lane (auth, delivery, alarm, drills) on a real broker; both images are pinned by digest in image.lock; see scripts/rabbitmq-live.sh
test:
	bash $(SCRIPTS)/rabbitmq-live.sh

# `up` renders the secrets once (dev CA, certificates, password files, definitions with real
# hashes) and refuses to start on a definitions.json that no longer matches the reviewed source.
up:
	test -e $${RABBITMQ_SECRETS_DIR:-secrets}/definitions.json || bash bootstrap/gen-secrets.sh $${RABBITMQ_SECRETS_DIR:-secrets}
	python3 -I $(SCRIPTS)/rabbitmq_defs.py fresh $(abspath $(CURDIR)/..) $${RABBITMQ_SECRETS_DIR:-secrets}/definitions.json
	docker compose up -d
