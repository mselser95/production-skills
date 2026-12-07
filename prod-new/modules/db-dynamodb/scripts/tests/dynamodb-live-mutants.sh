#!/usr/bin/env bash
# shellcheck disable=SC2317  # cleanup() is reached through the EXIT trap
# dynamodb-live-mutants.sh - MANUAL lane (Docker, not CI): proves the behaviour tests are not vacuous. For each mutant it breaks the
# GUARDED behaviour in a scratch copy of the test (drops the condition, the token, the pagination cursor...) and requires THAT test to turn
# red against the live emulator. A mutant whose anchor is absent is a failure, never a skip. Exit 0 only if every mutant is red.
set -uo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd)
PROJ=dyn-mut-$$
CLIENT_IMAGE=${CLIENT_IMAGE:-ps-ci:26.04}
T=$(mktemp -d "${TMPDIR:-/tmp}/dynamodb-mutants.XXXXXX")
dc() { docker compose -p "$PROJ" -f "$R/dynamodb/compose.yml" "$@"; }
cleanup() { dc down -v --remove-orphans >/dev/null 2>&1; case $T in */dynamodb-mutants.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
client() { timeout 110 docker run --rm --cpus 2 --pids-limit 256 --cap-drop ALL --user 1000:1000 -e HOME=/tmp -e TMPDIR=/tmp --network "${PROJ}_default" \
  --read-only --tmpfs /tmp -v "$1:/m:ro" -w /m "$CLIENT_IMAGE" python3 -I -B "${@:2}"; }
dc up -d --wait --wait-timeout 60 >/dev/null 2>&1 || { echo "FAIL emulator did not become healthy"; exit 1; }
client "$R" dynamodb/bootstrap/apply_tables.py >/dev/null || { echo "FAIL apply"; exit 1; }
bad=0; n=0
# mutant NAME TEST OLD NEW: replace OLD by NEW (first occurrence) in a scratch copy of the module; the test TEST must then FAIL.
mutant() {
  n=$((n+1)); local d=$T/m$n out
  mkdir -p "$d"; cp -R "$R/." "$d/"
  if ! python3 - "$d/scripts/tests/dynamodb-behaviour-test.py" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit("anchor not found: " + old)
open(p, "w").write(s.replace(old, new, 1))
PY
  then echo "FAIL $1: mutation did not apply"; bad=$((bad+1)); return; fi
  out=$(client "$d" scripts/tests/dynamodb-behaviour-test.py --only "$2" 2>&1)
  case "$out" in *"behaviour: 0 ok, 1 failed"*) echo "RED  $1 (the test caught it)" ;; *) echo "FAIL $1: the test stayed green: $(tail -n 2 <<<"$out")"; bad=$((bad+1)) ;; esac
}
mutant "lost-update: loser update carries no version condition" test_conditional_write_prevents_lost_update '"ConditionExpression": "version = :expected", "ExpressionAttributeNames": {"#st": "status"},
        "ExpressionAttributeValues": {":new": s("CANCELLED")' '"ExpressionAttributeNames": {"#st": "status"},
        "ExpressionAttributeValues": {":new": s("CANCELLED")'
mutant "idempotency: the second claim is not conditional" test_idempotent_write_with_client_token '"ConditionExpression": "attribute_not_exists(PK)", "ReturnValuesOnConditionCheckFailure": "ALL_OLD",
        "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s("second")' '"ReturnValuesOnConditionCheckFailure": "ALL_OLD",
        "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s("second")'
mutant "transaction: stale-version condition removed from the profile update" test_transaction_is_all_or_nothing '"ConditionExpression": "version = :expected",
                        "ExpressionAttributeValues": {":one"' '"ExpressionAttributeValues": {":one"'
mutant "pagination: the cursor is never passed on" test_pagination_returns_every_item_exactly_once '**({"ExclusiveStartKey": start} if start else {}),' ''
mutant "pagination: a partial page is dropped" test_pagination_returns_every_item_exactly_once 'seen += [it["SK"]["S"] for it in page["Items"]]' 'seen += [it["SK"]["S"] for it in page["Items"]][:9]'
mutant "size: the oversized item is only 300 KB" test_item_over_400kb_is_refused '"x" * 409600' '"x" * 300000'
mutant "gsi: wrong index key" test_gsi_read_is_eventual_never_read_your_writes '":gpk": s("ORDER#" + oid)}})["Items"])' '":gpk": s("ORDER#x" + oid)}})["Items"])'
echo "mutants: $n run, $bad not red"
[ "$bad" = 0 ]
