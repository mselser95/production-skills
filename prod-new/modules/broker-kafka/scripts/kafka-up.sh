#!/usr/bin/env bash
# kafka-up.sh - start (or stop with `down`) the dev stack with the observability overlay.
# The exporter password reaches kafka_exporter through an ARGUMENT FILE, never its argv or environment: this script writes
# secrets/kafka_exporter_args (one flag per line, only the SASL password) and the exporter expands `@<file>` itself
# (kingpin v2.4.0 parser.go ExpandArgsFromFile, enabled by default: https://github.com/alecthomas/kingpin/blob/v2.4.0/parser.go).
# kafka_exporter v1.11.0 has no password-file flag (https://github.com/danielqsj/kafka_exporter#flags); its other route is the SASL_USER_PASSWORD
# environment variable, which is what this replaces. UNPROVEN in the image: a live run must see the exporter scrape (kafka_up 1) and
# `docker inspect` / `ps` show no password.
set -euo pipefail
cd "${KAFKA_DIR:-$(dirname "${BASH_SOURCE[0]}")/../kafka}"
# printf is a shell builtin (no argv). 0644: the exporter runs as uid 65534, another uid; secrets/ is 0700 and git-ignored, so the host side stays closed.
( umask 077; printf -- '--sasl.password=%s\n' "$(cat secrets/kafka_exporter_password)" >secrets/kafka_exporter_args ); chmod 644 secrets/kafka_exporter_args
f=(-f compose.yml -f compose.observability.yml)
case "${1:-up}" in
  up) docker compose "${f[@]}" up -d --wait --wait-timeout 150 ;;
  down) docker compose "${f[@]}" down -v ;;
  *) echo "usage: kafka-up.sh [up|down]" >&2; exit 2 ;;
esac
