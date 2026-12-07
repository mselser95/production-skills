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
from ddb import DdbError, call  # noqa: E402

TABLE = "app_orders"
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


@covers("A1", "A7")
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


@covers("A5")
def test_idempotent_write_with_client_token():
    token = "t" + uuid.uuid4().hex
    expires = int(time.time()) + 3600
    call("PutItem", {"TableName": TABLE, "ConditionExpression": "attribute_not_exists(PK)", "ReturnValuesOnConditionCheckFailure": "ALL_OLD",
                     "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s("first"), "expires_at": n(expires)}})
    err = expect_error("ConditionalCheckFailedException", lambda: call("PutItem", {
        "TableName": TABLE, "ConditionExpression": "attribute_not_exists(PK)", "ReturnValuesOnConditionCheckFailure": "ALL_OLD",
        "Item": {"PK": s("IDEMP#" + token), "SK": s("IDEMP"), "order_id": s("second"), "expires_at": n(expires)}}))
    assert err.body.get("Item", {}).get("order_id") == s("first"), "the refused retry must be answered with the stored result"
    got = call("GetItem", {"TableName": TABLE, "Key": {"PK": s("IDEMP#" + token), "SK": s("IDEMP")}, "ConsistentRead": True})["Item"]
    assert got["order_id"] == s("first")


@covers("A4", "A6")
def test_transaction_is_all_or_nothing():
    cid = "c" + uuid.uuid4().hex[:8]
    pkey = {"PK": s("CUSTOMER#" + cid), "SK": s("PROFILE")}
    call("PutItem", {"TableName": TABLE, "Item": dict(pkey, order_count=n(0), version=n(1)), "ConditionExpression": "attribute_not_exists(PK)"})

    def place(oid, expected_version):
        return call("TransactWriteItems", {"TransactItems": [
            {"Put": {"TableName": TABLE, "Item": order_item(cid, oid), "ConditionExpression": "attribute_not_exists(PK)"}},
            {"Update": {"TableName": TABLE, "Key": pkey, "UpdateExpression": "SET order_count = order_count + :one, version = :next",
                        "ConditionExpression": "version = :expected",
                        "ExpressionAttributeValues": {":one": n(1), ":next": n(expected_version + 1), ":expected": n(expected_version)}}}]})

    place("o-ok", 1)
    prof = call("GetItem", {"TableName": TABLE, "Key": pkey, "ConsistentRead": True})["Item"]
    assert prof["order_count"] == n(1) and prof["version"] == n(2)
    # second item's condition fails (stale version) -> the FIRST item (a brand-new order) must not exist either
    err = expect_error("TransactionCanceledException", lambda: place("o-never", 1))
    reasons = [r.get("Code") for r in err.body.get("CancellationReasons", [])]
    assert reasons == ["None", "ConditionalCheckFailed"], reasons
    gone = call("GetItem", {"TableName": TABLE, "Key": {"PK": s("CUSTOMER#" + cid), "SK": s("ORDER#o-never")}, "ConsistentRead": True})
    assert "Item" not in gone, "a cancelled transaction left its first write behind"
    prof = call("GetItem", {"TableName": TABLE, "Key": pkey, "ConsistentRead": True})["Item"]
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
            out = call("BatchWriteItem", {"RequestItems": {TABLE: batch}})
            assert not out.get("UnprocessedItems"), "a batch write left unprocessed items; the writer must re-drive them"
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
    assert len(got) == 1 and got[0]["customer_id"] == s(cid) and got[0]["status"] == s("NEW"), "converged index read must return the projected attributes"
    assert "total_cents" not in got[0], "INCLUDE projection must not carry attributes outside the list"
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
        t0 = time.monotonic()
        try:
            fn()
            print("PASS %s (%.2fs)" % (fn.__name__, time.monotonic() - t0))
        except Exception as e:  # a failing test is reported with its reason, never retried
            bad += 1
            print("FAIL %s (%.2fs): %s: %s" % (fn.__name__, time.monotonic() - t0, type(e).__name__, e))
    print("behaviour: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
