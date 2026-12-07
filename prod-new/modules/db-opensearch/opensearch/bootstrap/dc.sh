#!/usr/bin/env bash
# dc.sh [--obs] ARGS... - operator entry point: docker compose for this module through lib.sh's dc (explicit -f files, no implicit
# .env, no COMPOSE_* from the caller). Project name: OS_PROJECT (default dbopensearch).  bash opensearch/bootstrap/dc.sh up -d opensearch
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
dc "${OS_PROJECT:-dbopensearch}" "$@"
