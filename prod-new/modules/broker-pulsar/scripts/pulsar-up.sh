#!/usr/bin/env bash
# pulsar-up.sh - dev start: secrets (once), the broker, then the admin step. Run from anywhere.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$root/pulsar"
[ -s secrets/pulsar_admin_token ] || bash bootstrap/init.sh
PULSAR_UID=$(id -u) docker compose up -d --wait
cid=$(PULSAR_UID=$(id -u) docker compose ps -q pulsar)
PULSAR_CONTAINER=$cid bash bootstrap/apply.sh
