#!/usr/bin/env bash
# dc.sh ARGS... - operator entry point: docker compose for this module through lib.sh's dc. Project: SQLSERVER_PROJECT (default dbsqlserver).
#   ACCEPT_EULA=Y bash sqlserver/bootstrap/dc.sh up -d --wait sqlserver
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
dc "${SQLSERVER_PROJECT:-dbsqlserver}" "$@"
