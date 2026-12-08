#!/usr/bin/env python3
"""dynamodb-behaviour-test.py [--list | --only TEST]: behaviour tests against a DynamoDB LOCAL emulator (python3 standard library only).

Run inside the compose network by scripts/dynamodb-live.sh (DDB_ENDPOINT, default http://dynamodb:8000). `--list` prints the test
names and needs no emulator (the selftest counts them). The emulator accepts any credentials; this proves the DESIGN and the
client-side contract, not the service: README section "True only in the service".

Every test takes unique ids (uuid) so tests do not depend on each other or on order. Races are never hoped for: each
interleaving is built by hand (read, read, write, write).
"""
import os
import sys
import time
import uuid

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "bootstrap"))
from ddb import SENT, DdbError, begin_test, call  # noqa: E402
from retry import batch_write_all  # noqa: E402

TABLE = "app_orders"
ALLOWED_OPS = {"GetItem", "Query", "PutItem", "UpdateItem", "TransactWriteItems", "BatchWriteItem", "DescribeTable", "CreateTable", "UpdateTable",
               "DescribeTimeToLive", "UpdateTimeToLive", "DescribeContinuousBackups", "UpdateContinuousBackups"}
TESTS = []


def covers(*pattern_ids):
    """Marks a test as the exerciser of access patterns (dynamodb/access/patterns.json); the check reads this decorator's literal arguments."""
    def deco(fn):
        fn.covers = pattern_ids
        TESTS.append(fn)
        return fn
    return deco


def s(v):
    return {"S": v}


def n(v):
    return {"N": str(v)}


def eventually(fn, seconds=5.0):
    """Polls fn until it returns a truthy value or the deadline passes. The real GSI is eventually consistent: a read-your-writes
    assertion on an index is wrong there, so every index read goes through here and a test only asserts what holds after convergence."""
    deadline = time.monotonic() + seconds
    while True:
        got = fn()
        if got:
            return got
        if time.monotonic() >= deadline:
            return got
        time.sleep(0.05)


def expect_error(code, fn):
    try:
        fn()
    except DdbError as e:
        assert e.code == code, "expected %s, got %s" % (code, e)
        return e
    raise AssertionError("expected %s, call succeeded" % code)


def order_item(cid, oid, status="NEW", version=1, pad=""):
    it = {"PK": s("CUSTOMER#" + cid), "SK": s("ORDER#" + oid), "GSI1PK": s("ORDER#" + oid), "GSI1SK": s("ORDER"),
          "customer_id": s(cid), "status": s(status), "version": n(version), "total_cents": n(1999)}
    if pad:
        it["pad"] = s(pad)
    return it


@covers("A1", "A6")
def test_conditional_write_prevents_lost_update():
    cid, oid = "c" + uuid.uuid4().hex[:8], "o" + uuid.uuid4().hex[:8]
    call("PutItem", {"TableName": TABLE, "Item": order_item(cid, oid), "ConditionExpression": "attribute_not_exists(PK)"})
    key = {"PK": s("CUSTOMER#" + cid), "SK": s("ORDER#" + oid)}
    # two writers both read version 1 (the interleaving is built here, not hoped for)
    a = call("GetItem", {"TableName": TABLE, "Key": key, "ConsistentRead": True})["Item"]
    b = call("GetItem", {"TableName": TABLE, "Key": key, "ConsistentRead": True})["Item"]
    assert a["version"] == b["version"] == n(1)
    call("UpdateItem", {"TableName": TABLE, "Key": key, "UpdateExpression": "SET #st = :new, version = :next",
                        "ConditionExpression": "version = :expected", "ExpressionAttributeNames": {"#st": "status"},
                        "ExpressionAttributeValues": {":new": s("PAID"), ":next": n(2), ":expected": n(1)}})
    err = expect_error("ConditionalCheckFailedException", lambda: call("UpdateItem", {
        "TableName": TABLE, "Key": key, "UpdateExpression": "SET #st = :new, version = :next",
        "ConditionExpression": "version = :expected", "ExpressionAttributeNames": {"#st": "status"},
        "ExpressionAttributeValues": {":new": s("CANCELLED"), ":next": n(2), ":expected": n(1)}}))
    assert "Message" in err.body or "message" in err.body
    now = call("GetItem", {"TableName": TABLE, "Key": key, "ConsistentRead": True})["Item"]
    assert now["status"] == s("PAID") and now["version"] == n(2), "the loser must not overwrite the winner"
    # negative control: the SAME second write without the condition silently overwrites, which is the lost update the version prevents
    call("PutItem", {"TableName": TABLE, "Item": order_item(cid, oid, status="CANCELLED", version=2)})
    lost = call("GetItem", {"TableName": TABLE, "Key": key, "ConsistentRead": True})["Item"]
    assert lost["status"] == s("CANCELLED"), "control: an unconditional put must overwrite (else this test proves nothing)"


def new_customer(cid):
    call("PutItem", {"TableName": TABLE, "Item": {"PK": s("CUSTOMER#" + cid), "SK": s("PROFILE"), "order_count": n(0), "version": n(1)},
                     "ConditionExpression": "attribute_not_exists(PK)"})


def place_order(cid, oid, token, expected_version, now, ttl=3600):
    """The ONE write path for an order: order item, idempotency token and profile counter in one TransactWriteItems. It sends no
    ClientRequestToken (README says how that differs); the token here is an item, durable and expiring with the TTL attribute."""
    return call("TransactWriteItems", {"TransactItems": [
        {"Put": {"TableName": TABLE, "Item": order_item(cid, oid), "ConditionExpression": "attribute_not_exists(PK)"}},
        {"Put": {"TableName": TABLE, "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s(oid), "expires_at": n(now + ttl)},
                 "ConditionExpression": "attribute_not_exists(PK) OR expires_at < :now", "ExpressionAttributeValues": {":now": n(now)},
                 "ReturnValuesOnConditionCheckFailure": "ALL_OLD"}},
        {"Update": {"TableName": TABLE, "Key": {"PK": s("CUSTOMER#" + cid), "SK": s("PROFILE")},
                    "UpdateExpression": "SET order_count = order_count + :one, version = :next",
                    "ConditionExpression": "version = :expected",
                    "ExpressionAttributeValues": {":one": n(1), ":next": n(expected_version + 1), ":expected": n(expected_version)}}}]})


def item_of(pk, sk):
    return call("GetItem", {"TableName": TABLE, "Key": {"PK": s(pk), "SK": s(sk)}, "ConsistentRead": True}).get("Item")


@covers("A5")
def test_replay_with_same_token_is_refused_and_leaves_no_second_order():
    cid, token, now = "c" + uuid.uuid4().hex[:8], "t" + uuid.uuid4().hex, int(time.time())
    new_customer(cid)
    place_order(cid, "o-first", token, 1, now)
    err = expect_error("TransactionCanceledException", lambda: place_order(cid, "o-second", token, 2, now))
    reasons = err.body.get("CancellationReasons", [])
    assert [r.get("Code") for r in reasons] == ["None", "ConditionalCheckFailed", "None"]
    # the replay is answered from the cancellation itself: ALL_OLD returns the stored token item, whose order_id names the first order
    assert reasons[1].get("Item", {}).get("order_id") == s("o-first"), "ALL_OLD must return the token item in the cancellation reason"
    assert item_of("CUSTOMER#" + cid, "ORDER#o-second") is None, "a replay must not leave a second order"
    assert item_of("IDEMP#" + token, "IDEMP")["order_id"] == s("o-first"), "the token still names the first order"
    prof = item_of("CUSTOMER#" + cid, "PROFILE")
    assert prof["order_count"] == n(1) and prof["version"] == n(2), "the counter moved once"


@covers("A5")
def test_failed_order_put_leaves_no_token_item():
    cid, token, now = "c" + uuid.uuid4().hex[:8], "t" + uuid.uuid4().hex, int(time.time())
    new_customer(cid)
    call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "o-taken")})   # the order id is already used: the FIRST action of the transaction fails
    err = expect_error("TransactionCanceledException", lambda: place_order(cid, "o-taken", token, 1, now))
    assert [r.get("Code") for r in err.body.get("CancellationReasons", [])] == ["ConditionalCheckFailed", "None", "None"]
    assert item_of("IDEMP#" + token, "IDEMP") is None, "all-or-nothing includes the token: none may be left behind"
    assert item_of("CUSTOMER#" + cid, "PROFILE")["version"] == n(1)


@covers("A5")
def test_expired_token_can_be_reclaimed():
    cid, token, now = "c" + uuid.uuid4().hex[:8], "t" + uuid.uuid4().hex, int(time.time())
    new_customer(cid)
    # an expired token that TTL has NOT deleted yet (in the service that lag is days): it must not block a new claim
    call("PutItem", {"TableName": TABLE, "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s("o-old"), "expires_at": n(now - 10)}})
    place_order(cid, "o-new", token, 1, now)
    assert item_of("IDEMP#" + token, "IDEMP")["order_id"] == s("o-new")
    assert item_of("CUSTOMER#" + cid, "ORDER#o-new") is not None


@covers("A4", "A5")
def test_transaction_is_all_or_nothing():
    cid, token, now = "c" + uuid.uuid4().hex[:8], "t" + uuid.uuid4().hex, int(time.time())
    new_customer(cid)
    place_order(cid, "o-ok", "ok" + token, 1, now)
    prof = call("GetItem", {"TableName": TABLE, "Key": {"PK": s("CUSTOMER#" + cid), "SK": s("PROFILE")}, "ConsistentRead": True})["Item"]
    assert prof["order_count"] == n(1) and prof["version"] == n(2)
    # the profile's condition (stale version) fails: the order AND the token written by the other actions must not exist
    err = expect_error("TransactionCanceledException", lambda: place_order(cid, "o-never", token, 1, now))
    assert [r.get("Code") for r in err.body.get("CancellationReasons", [])] == ["None", "None", "ConditionalCheckFailed"]
    assert item_of("CUSTOMER#" + cid, "ORDER#o-never") is None, "a cancelled transaction left its order behind"
    assert item_of("IDEMP#" + token, "IDEMP") is None, "a cancelled transaction left its token behind"
    prof = item_of("CUSTOMER#" + cid, "PROFILE")
    assert prof["order_count"] == n(1) and prof["version"] == n(2), "the profile must be untouched"


@covers("A2")
def test_pagination_returns_every_item_exactly_once():
    for total in (50, 53):   # 50 is a multiple of the page size: the service may hand back a LastEvaluatedKey on the last full page, then an empty page
        cid = "c" + uuid.uuid4().hex[:8]
        want = set()
        for i in range(0, total, 25):
            batch = []
            for j in range(i, min(i + 25, total)):
                oid = "o%04d" % j
                want.add("ORDER#" + oid)
                batch.append({"PutRequest": {"Item": order_item(cid, oid)}})
            batch_write_all({TABLE: batch})   # re-drives UnprocessedItems, raises if any is left: a batch write is never reported done with items dropped
        seen, pages, start = [], 0, None
        while True:
            page = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)", "Limit": 10,
                                  "ScanIndexForward": False, **({"ExclusiveStartKey": start} if start else {}),
                                  "ExpressionAttributeValues": {":pk": s("CUSTOMER#" + cid), ":prefix": s("ORDER#")}})
            pages += 1
            assert pages <= total // 10 + 3, "pagination did not terminate"
            seen += [it["SK"]["S"] for it in page["Items"]]
            start = page.get("LastEvaluatedKey")
            if not start:
                break
        assert len(seen) == len(set(seen)) == total and set(seen) == want, "every item exactly once: got %d unique of %d" % (len(set(seen)), len(seen))
        assert seen == sorted(seen, reverse=True), "ScanIndexForward=false must return newest first"
    # the 1 MB page cap: 8 items of 200 KB cannot come back in one response even with no Limit
    cid = "c" + uuid.uuid4().hex[:8]
    pad = "x" * 200000
    for j in range(8):
        call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "big%d" % j, pad=pad)})
    first = call("Query", {"TableName": TABLE, "KeyConditionExpression": "PK = :pk AND begins_with(SK, :prefix)",
                           "ExpressionAttributeValues": {":pk": s("CUSTOMER#" + cid), ":prefix": s("ORDER#")}})
    assert first.get("LastEvaluatedKey") and len(first["Items"]) < 8, "a result set over 1 MB must be paged by the service"


@covers("A3")
def test_gsi_read_is_eventual_never_read_your_writes():
    cid, oid = "c" + uuid.uuid4().hex[:8], "o" + uuid.uuid4().hex[:8]
    call("PutItem", {"TableName": TABLE, "Item": order_item(cid, oid)})
    # NO assertion that the index sees the write immediately: in the service it may not for a while. Poll to convergence, then assert.
    got = eventually(lambda: call("Query", {"TableName": TABLE, "IndexName": "gsi1_order_id", "KeyConditionExpression": "GSI1PK = :gpk",
                                            "Limit": 1, "ExpressionAttributeValues": {":gpk": s("ORDER#" + oid)}})["Items"])
    assert len(got) == 1 and got[0]["PK"] == s("CUSTOMER#" + cid) and got[0]["status"] == s("NEW"), "converged index read returns the keys and the projected status"
    assert "total_cents" not in got[0], "INCLUDE projection must not carry attributes outside the list: a full order is a table GetItem (A1)"
    # a consistent read on an index is refused by the service; the emulator must agree
    expect_error("ValidationException", lambda: call("Query", {
        "TableName": TABLE, "IndexName": "gsi1_order_id", "ConsistentRead": True, "KeyConditionExpression": "GSI1PK = :gpk",
        "ExpressionAttributeValues": {":gpk": s("ORDER#" + oid)}}))


@covers()
def test_item_over_400kb_is_refused():
    cid = "c" + uuid.uuid4().hex[:8]
    expect_error("ValidationException", lambda: call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "huge", pad="x" * 409600)}))
    call("PutItem", {"TableName": TABLE, "Item": order_item(cid, "edge", pad="x" * 399000)})   # the control: a large item under the cap lands


@covers()
def test_apply_is_idempotent_and_ttl_is_declared():
    here = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, os.path.join(here, "..", "..", "dynamodb", "bootstrap"))
    import apply_tables
    schema = apply_tables.load(os.path.join(here, "..", "..", "dynamodb", "schemas", "orders.table.json"))
    steps = apply_tables.apply(schema, None)
    assert all(x.startswith("emulator-ignored") for x in steps), "a second apply must change nothing, got %s" % steps
    ttl = call("DescribeTimeToLive", {"TableName": TABLE})["TimeToLiveDescription"]
    assert ttl["AttributeName"] == "expires_at" and ttl["TimeToLiveStatus"] in ("ENABLED", "ENABLING")
    # what is NOT asserted: that an expired item disappears. In the service that happens in the background, up to days later.
    drift = dict(schema, key_schema=[{"AttributeName": "PK", "KeyType": "HASH"}])
    try:
        apply_tables.apply(drift, None)
    except SystemExit as e:
        assert "REFUSED" in str(e)
    else:
        raise AssertionError("a changed key schema must be refused")


def check_recorded_operations():
    """Second line of defence under the static gate, against HONEST drift (not a sandbox). The client recorded every request with the test that sent
    it and the key / condition expressions it carried (ddb.SENT; this function only reads it). A declared pattern counts as exercised only if ITS OWN
    test sent the declared operation on the declared index WITH the declared expression (patterns.json is the single source): a Query that lost its
    begins_with, or a conditional write that lost its condition, leaves the pattern unexercised. An operation outside ALLOWED_OPS fails the run."""
    import json
    sent = {(t, op, ix or "table", ex) for t, op, _tbl, ix, ex in SENT}
    pats = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "access", "patterns.json")))["patterns"]

    def exercised(p):
        want = " ".join(p["key_condition"].split())
        return any(t == p["test"] and op == p["operation"] and ix == p["index"] and (op == "GetItem" or want in ex) for t, op, ix, ex in sent)
    missing = [p["id"] for p in pats if not exercised(p)]
    scans = sorted({op for _t, op, _tbl, _ix, _ex in SENT if op not in ALLOWED_OPS})
    print("ops-recorder: %d requests, %d distinct (test, operation, index, expressions)" % (len(SENT), len(sent)))
    if missing or scans:
        print("FAIL ops-recorder: patterns whose own test never sent the declared operation/index/expression %s, forbidden operations sent %s" % (missing, scans))
        return 1
    return 0


def main(argv):
    if argv[1:] == ["--list"]:
        for fn in TESTS:
            print(fn.__name__)
        return 0
    only = argv[2] if len(argv) == 3 and argv[1] == "--only" else None
    run = [fn for fn in TESTS if only in (None, fn.__name__)]
    if not run:
        print("no test named %s" % only, file=sys.stderr)
        return 2
    bad = 0
    for fn in run:
        begin_test(fn.__name__)
        t0 = time.monotonic()
        try:
            fn()
            print("PASS %s (%.2fs)" % (fn.__name__, time.monotonic() - t0))
        except Exception as e:  # a failing test is reported with its reason, never retried
            bad += 1
            print("FAIL %s (%.2fs): %s: %s" % (fn.__name__, time.monotonic() - t0, type(e).__name__, e))
    if only is None:
        bad += check_recorded_operations()
    print("behaviour: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
