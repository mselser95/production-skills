#!/usr/bin/env bash
# kafka-up.sh - start (or stop with `down`) the dev stack with the observability overlay.
# Passes the exporter password from the secret file into the environment of ONE compose call.
set -euo pipefail
cd "${KAFKA_DIR:-$(dirname "${BASH_SOURCE[0]}")/../kafka}"
KAFKA_EXPORTER_PASSWORD="$(cat secrets/kafka_exporter_password)"; export KAFKA_EXPORTER_PASSWORD
f=(-f compose.yml -f compose.observability.yml)
case "${1:-up}" in
  up) docker compose "${f[@]}" up -d --wait --wait-timeout 150 ;;
  down) docker compose "${f[@]}" down -v ;;
  *) echo "usage: kafka-up.sh [up|down]" >&2; exit 2 ;;
esac
