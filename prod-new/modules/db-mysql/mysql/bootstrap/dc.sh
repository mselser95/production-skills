#!/usr/bin/env bash
# dc.sh [--obs] ARGS... - operator entry point: docker compose for this module through lib.sh's dc (explicit -f files, no implicit .env,
# no COMPOSE_* from the caller). Project name: MYSQL_PROJECT (default dbmysql). Run from anywhere:  bash mysql/bootstrap/dc.sh up -d --wait mysql
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
dc "${MYSQL_PROJECT:-dbmysql}" "$@"
