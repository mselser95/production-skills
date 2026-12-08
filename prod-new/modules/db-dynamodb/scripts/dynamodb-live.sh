#!/usr/bin/env bash
# shellcheck disable=SC2317  # cleanup() is reached through the EXIT trap
# dynamodb-live.sh - starts DynamoDB Local (compose, pinned by digest), applies the table definition, runs the behaviour tests, tears down.
# Needs Docker and the pinned image; NOT in CI. It runs the behaviour tests, the migration-ledger tests (live and hermetic), the retry-contract tests and the state-probe tests (the series the alerts read, each state produced for real). One container for the emulator, one short-lived client container (the CI image, python3).
#   dynamodb-live.sh      exit 0 only if apply + every behaviour test pass
# Everything it creates is named by its own compose project (dyn-live-<pid>) and removed on exit; it never touches other containers.
# The emulator proves the DESIGN (conditions, transactions, pagination, size cap); it proves NOTHING about throttling, hot partitions,
# GSI lag, TTL timing, PITR, IAM or encryption: see README, "True only in the service".
set -uo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
PROJ=${DYN_LIVE_PROJECT:-dyn-live-$$}   # a caller may name the compose project (and so every container) itself
CLIENT_IMAGE=${CLIENT_IMAGE:-ps-ci:26.04}
dc() { docker compose -p "$PROJ" -f "$R/dynamodb/compose.yml" "$@"; }
cleanup() { dc down -v --remove-orphans >/dev/null 2>&1; }
trap cleanup EXIT
t0=$SECONDS
dc up -d --wait --wait-timeout 60 || { echo "FAIL emulator did not become healthy"; exit 1; }
echo "emulator up after $((SECONDS - t0))s"
run_client() {
  timeout 110 docker run --rm --name "${PROJ}-client-$$" --cpus 2 --pids-limit 256 --cap-drop ALL --user 1000:1000 -e HOME=/tmp -e TMPDIR=/tmp -e PYTHONDONTWRITEBYTECODE=1 \
    --network "${PROJ}_default" --read-only --tmpfs /tmp -v "$R:/m:ro" -w /m "$CLIENT_IMAGE" python3 -I -B "$@"
}
run_client dynamodb/bootstrap/apply_tables.py || { echo "FAIL apply_tables"; exit 1; }
second=$(run_client dynamodb/bootstrap/apply_tables.py 2>&1)
case "$second" in unchanged*|emulator-ignored*) echo "PASS second apply changed nothing: $second" ;; *) echo "FAIL second apply changed something: $second"; exit 1 ;; esac
run_client scripts/tests/dynamodb-behaviour-test.py
rc=$?
run_client scripts/tests/dynamodb-migrations-test.py || rc=1
run_client scripts/tests/dynamodb-retry-test.py || rc=1
run_client scripts/tests/dynamodb-probe-test.py || rc=1
echo "total $((SECONDS - t0))s"
exit "$rc"
