#!/usr/bin/env bash
# lib.sh - sourced. dc: the ONE place `docker compose` is called (explicit -f, no implicit .env, no COMPOSE_* from the caller).
# hex16le: a password as the hex of its UTF-16LE bytes, so the SQL text only ever carries hex digits (never the password itself).
dc() {
  local proj=$1 here ov=(); shift
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  [ "${SQLSERVER_OBS:-}" = 1 ] && ov=(-f "$here/compose.observability.yml")
  env -u COMPOSE_FILE -u COMPOSE_PROFILES -u COMPOSE_PROJECT_NAME -u COMPOSE_ENV_FILES -u COMPOSE_PATH_SEPARATOR -u COMPOSE_IGNORE_ORPHANS -u DOCKER_HOST -u DOCKER_CONTEXT \
    docker compose --project-directory "$here" --env-file /dev/null -p "$proj" -f "$here/compose.yml" ${ov[@]+"${ov[@]}"} "$@"
}
hex16le() { printf '%s' "$1" | iconv -f UTF-8 -t UTF-16LE | od -An -v -tx1 | tr -d ' \n'; }
