#!/usr/bin/env bash
# cache-memcached-guards-live.sh - LIVE proof of the guarded operations of memcached/CLIENT.md on the real pinned
# server (docker + the pinned image + the CI image; NOT hermetic, NOT part of the selftest). The dev profile of
# compose.yml, then scripts/cache-memcached-guards-probe.py inside a container on its internal network:
#   - cache-aside stale-set race closed with gets/add/cas (and with meta mg/md/ms), a second reader's `add` fails
#   - the version guard: add for an absent key, gets + compare + cas for a present one, a tombstone
#   - TTL units: whole seconds, 0 never expires, above 30 days is an absolute timestamp
# Containers and networks carry the project name mcg<pid> and are removed by it. Exit 0 = every probe passed.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
unit="$here/../memcached"
cli="${CLI_IMAGE:-ps-ci:26.04}"
p="mcg$$"
cleanup() {
  docker compose -p "$p" -f "$unit/compose.yml" down -v --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker compose -p "$p" -f "$unit/compose.yml" up -d --wait >/dev/null
rc=0
timeout 100 docker run --rm --init --cpus 1 --user 1000:1000 --pids-limit 100 --network "${p}_mc" \
  -v "$here/cache-memcached-guards-probe.py:/p.py:ro" "$cli" python3 -I /p.py memcached || rc=$?
[ "$rc" = 0 ] && echo "cache-memcached-guards-live: OK" || echo "cache-memcached-guards-live: FAIL"
exit "$rc"
