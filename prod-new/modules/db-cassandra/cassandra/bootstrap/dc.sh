#!/usr/bin/env bash
# dc.sh [--obs] ARGS... - the ONE docker compose entry point for this module: explicit -f files, no implicit .env, no COMPOSE_*
# from the caller. Project name: CASSANDRA_PROJECT (default dbcassandra). Example: bash cassandra/bootstrap/dc.sh up -d --wait cassandra
set -euo pipefail
dc() {
  local p=$1 d v; local -a fl un
  shift
  d=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  fl=(-f "$d/compose.yml")
  if [ "${1:-}" = "--obs" ]; then fl+=(-f "$d/compose.observability.yml"); shift; fi
  un=()
  for v in $(compgen -e); do case $v in COMPOSE_*) un+=(-u "$v");; esac; done
  env ${un[@]+"${un[@]}"} docker compose --env-file /dev/null --project-directory "$d" -p "$p" ${fl[@]+"${fl[@]}"} "$@"
}
dc "${CASSANDRA_PROJECT:-dbcassandra}" "$@"
