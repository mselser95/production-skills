#!/usr/bin/env bash
# e2e-pg.sh: run the CRUD integration lane (tag integration) against a REAL Postgres.
# INTEGRATION_PG_DSN set -> use it as is. Unset -> start a throwaway container from
# the LOCAL postgres image (never pulls: a missing image FAILS), run, remove only it.
# usage: e2e-pg.sh <go test args...>
set -euo pipefail
if [ -n "${INTEGRATION_PG_DSN:-}" ]; then
  exec go test "$@"
fi
# postgres:17-alpine, pinned by digest (the tag is inside the ref)
image="${E2E_PG_IMAGE:-postgres:17-alpine@sha256:69bacad2d537e24ac7f3e54cf875c3f0c2e8a985a40db3f63d27ab777748cd67}"
docker image inspect "$image" >/dev/null 2>&1 || { echo "e2e-pg: local image $image missing (this script never pulls: docker pull the digest-pinned default once, or set INTEGRATION_PG_DSN instead)" >&2; exit 1; }
name="e2e-pg-$$-$RANDOM"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT
# A per-run random password for the throwaway container: never a literal in the repo.
pgpw="pg$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
docker run -d --init --rm --cpus 2 --pids-limit 2048 --name "$name" -e POSTGRES_PASSWORD="$pgpw" -p 127.0.0.1::5432 "$image" >/dev/null
port=$(docker port "$name" 5432/tcp | head -n1 | sed 's/.*://')
for _ in $(seq 1 60); do
  docker exec "$name" pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1 && break
  sleep 1
done
docker exec "$name" pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1 || { echo "e2e-pg: postgres never became ready" >&2; exit 1; }
sleep 1
INTEGRATION_PG_DSN="postgres://postgres:${pgpw}@127.0.0.1:${port}/postgres?sslmode=disable" go test "$@"
