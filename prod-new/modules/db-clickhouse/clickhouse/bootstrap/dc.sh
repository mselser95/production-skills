#!/usr/bin/env bash
# dc.sh [--obs] ARGS... - operator entry point: docker compose for this module through lib.sh's dc (explicit -f files, no implicit .env,
# no COMPOSE_* from the caller). Project name: CLICKHOUSE_PROJECT (default dbclickhouse). Run from anywhere:  bash clickhouse/bootstrap/dc.sh up -d --wait clickhouse
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
dc "${CLICKHOUSE_PROJECT:-dbclickhouse}" "$@"
