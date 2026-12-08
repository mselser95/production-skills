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
mutant "replay: the token condition accepts a live token" test_replay_with_same_token_is_refused_and_leaves_no_second_order 'expires_at < :now' 'expires_at > :now'
mutant "expired: an expired token blocks a new claim" test_expired_token_can_be_reclaimed '"attribute_not_exists(PK) OR expires_at < :now"' '"attribute_not_exists(PK)"'
mutant "token rollback: the order put is unconditional" test_failed_order_put_leaves_no_token_item '"Item": order_item(cid, oid), "ConditionExpression": "attribute_not_exists(PK)"}},' '"Item": order_item(cid, oid)}},'
mutant "transaction: stale-version condition removed from the profile update" test_transaction_is_all_or_nothing '"ConditionExpression": "version = :expected",
                    "ExpressionAttributeValues"' '"ExpressionAttributeValues"'
mutant "pagination: the cursor is never passed on" test_pagination_returns_every_item_exactly_once '**({"ExclusiveStartKey": start} if start else {}),' ''
mutant "pagination: a partial page is dropped" test_pagination_returns_every_item_exactly_once 'seen += [it["SK"]["S"] for it in page["Items"]]' 'seen += [it["SK"]["S"] for it in page["Items"]][:9]'
mutant "size: the oversized item is only 300 KB" test_item_over_400kb_is_refused '"x" * 409600' '"x" * 300000'
mutant "gsi: wrong index key" test_gsi_read_is_eventual_never_read_your_writes '":gpk": s("ORDER#" + oid)}})["Items"])' '":gpk": s("ORDER#x" + oid)}})["Items"])'
# fmutant NAME FILE OLD NEW TEST: like mutant, but breaks a MODULE file (migrate.py) and runs the migration tests' TEST against the live emulator
fmutant() {
  n=$((n+1)); local d=$T/m$n out
  mkdir -p "$d"; cp -R "$R/." "$d/"
  if ! python3 - "$d/$2" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if old not in s:
    sys.exit("anchor not found: " + old)
open(p, "w").write(s.replace(old, new, 1))
PY
  then echo "FAIL $1: mutation did not apply"; bad=$((bad+1)); return; fi
  out=$(client "$d" scripts/tests/dynamodb-migrations-test.py --only "$5" 2>&1)
  case "$out" in *"migrations: 0 ok, 1 failed"*) echo "RED  $1 (the test caught it)" ;; *) echo "FAIL $1: the test stayed green: $(tail -n 2 <<<"$out")"; bad=$((bad+1)) ;; esac
}
MG=dynamodb/bootstrap/migrate.py
FIN=':applied, applied_at = :at",
                                       "ConditionExpression": "claim_token = :tok AND #st = :started"'
fmutant "ledger: the claim accepts any state (two runners both apply)" $MG '"attribute_not_exists(step_id) OR (#st = :started AND lease_until < :now)"' '"attribute_exists(step_id) OR attribute_not_exists(step_id)"' test_second_runner_is_refused_while_the_first_holds_the_claim
fmutant "ledger: a live lease can be taken over" $MG '(#st = :started AND lease_until < :now)' '(#st = :started)' test_expired_lease_is_taken_over_and_a_live_one_is_not
fmutant "ledger: the record names the runner, not the claim token (shared pid-1 names)" $MG "$FIN" ':applied, applied_at = :at",
                                       "ConditionExpression": "runner = :me AND #st = :started"' test_same_runner_id_cannot_record_over_another_claim
fmutant "ledger: the claim is not rechecked before the action" $MG '            _still_mine(ledger, st, token, env)
' '' test_the_claim_is_rechecked_before_the_action_runs
fmutant "ledger: a short lease is not renewed before the action" $MG 'if left <= ACTION_BOUND_S:' 'if False:' test_renewal_on_the_emulator_extends_only_our_own_live_claim
fmutant "ledger: the renewal revives an expired lease" $MG ' AND lease_until > :now"' '"' test_renewal_on_the_emulator_extends_only_our_own_live_claim
fmutant "ledger: a failed action keeps its claim for the whole lease" $MG '            _release(ledger, st, token, env)
            raise' '            raise' test_a_failed_action_releases_the_claim_at_once
fmutant "ledger: a ledger row with no step file is ignored" $MG 'if _record(ledger, extra, env):' 'if False:' test_ledger_rows_without_a_step_file_are_refused
fmutant "ledger: the fingerprint ignores the schema file" $MG 'return {os.path.basename(SCHEMA_PATH): SCHEMA_PATH} if st["action"] == "apply_schema" else {}' 'return {}' test_an_edited_schema_file_refuses_the_applied_step
fmutant "ledger: apply_tables' SystemExit escapes" $MG 'except SystemExit as e:' 'except KeyError as e:' test_apply_schema_failure_is_a_normal_error_not_a_system_exit
fmutant "ledger: the destructive flag is not honoured" $MG 'if bad and not allow_destructive:' 'if False:' test_destructive_step_refuses_without_the_flag_and_before_anything_runs
fmutant "ledger: an edited history is accepted" $MG 'if rec["checksum"]["S"] == checksum:' 'if True:' test_an_edited_history_is_refused
# full-run mutant: the recorder, not the per-test assertions, must catch an operation outside the allowlist sent by a test
n=$((n+1)); d=$T/m$n; mkdir -p "$d"; cp -R "$R/." "$d/"
if ! python3 - "$d/scripts/tests/dynamodb-behaviour-test.py" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = 'call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "edge", pad="x" * 399000)})'
if old not in s:
    sys.exit("anchor not found")
open(p, "w").write(s.replace(old, old + '\n    call("S" + "can", {"TableName": TABLE})', 1))
PY
then echo "FAIL recorder: mutation did not apply"; bad=$((bad+1))
else
  out=$(client "$d" scripts/tests/dynamodb-behaviour-test.py 2>&1)
  case "$out" in *"FAIL ops-recorder"*) echo "RED  recorder: a Scan built at run time is caught by the client's own record of what it sent" ;; *) echo "FAIL recorder: stayed green: $(tail -n 3 <<<"$out")"; bad=$((bad+1)) ;; esac
fi
echo "mutants: $n run, $bad not red"
[ "$bad" = 0 ]
