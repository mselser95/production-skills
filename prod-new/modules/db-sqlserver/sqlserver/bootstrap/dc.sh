#!/usr/bin/env bash
# dc.sh ARGS... - operator entry point: docker compose for this module through lib.sh's dc. Project: SQLSERVER_PROJECT (default dbsqlserver).
#   ACCEPT_EULA=Y bash sqlserver/bootstrap/dc.sh up -d --wait sqlserver
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
[ "${1:-}" = "--obs" ] && { shift; export SQLSERVER_OBS=1; }   # add the exporter + Prometheus overlay (compose.observability.yml)
dc "${SQLSERVER_PROJECT:-dbsqlserver}" "$@"
