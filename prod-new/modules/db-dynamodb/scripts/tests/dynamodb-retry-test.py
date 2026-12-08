#!/usr/bin/env python3
"""dynamodb-retry-test.py [--list | --only TEST]: the retry contract of dynamodb/bootstrap/retry.py by FAULT INJECTION at the client boundary.

Hermetic: no emulator, no network, no real sleep. `send` is a scripted fake that returns or raises a fixed sequence; sleep, clock and the
random source are injected, so every delay is exact and the whole file runs in milliseconds. What this proves is the CLIENT's decision
(retry or not, how often, how long, what is re-driven); it proves nothing about how the service throttles (README, "True only in the service").
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "bootstrap"))
import retry  # noqa: E402
from ddb import DdbError  # noqa: E402

TESTS = []


def test(fn):
    TESTS.append(fn)
    return fn


class Rig:
    """A scripted client: each send pops the next outcome (an exception is raised, a dict returned); sleeps advance a fake clock."""
    def __init__(self, outcomes, call_cost=0.0, rng_value=1.0):
        self.outcomes, self.sent, self.slept, self.now, self.call_cost, self.rng_value = list(outcomes), [], [], 0.0, call_cost, rng_value

    def send(self, op, payload, endpoint=None):
        self.sent.append((op, payload))
        self.now += self.call_cost
        out = self.outcomes.pop(0) if self.outcomes else self.outcomes_default()
        if isinstance(out, Exception):
            raise out
        return out

    def outcomes_default(self):
        raise AssertionError("the client sent more requests than the script holds")

    def sleep(self, s):
        self.slept.append(s)
        self.now += s

    def kw(self, **more):
        return dict(send=self.send, sleep=self.sleep, clock=lambda: self.now, rng=lambda: self.rng_value, **more)


def err(code, **body):
    return DdbError(code, "injected", dict(body))


COND_PUT = {"TableName": "t", "Item": {"PK": {"S": "a"}}, "ConditionExpression": "attribute_not_exists(PK)"}
PLAIN_PUT = {"TableName": "t", "Item": {"PK": {"S": "a"}}}
ADD_UPDATE = {"TableName": "t", "Key": {"PK": {"S": "a"}}, "UpdateExpression": "ADD n :one", "ExpressionAttributeValues": {":one": {"N": "1"}}}
GET = {"TableName": "t", "Key": {"PK": {"S": "a"}}}


@test
def test_retried_then_succeeds():
    r = Rig([err("ThrottlingException"), err("InternalServerError"), {"ok": 1}])
    assert retry.call_with_retry("PutItem", COND_PUT, **r.kw()) == {"ok": 1}
    assert len(r.sent) == 3, "two failures then a success are three sends, got %d" % len(r.sent)
    # rng = 1.0 -> the delay is the cap of the attempt: BASE * 2**(attempt-1)
    assert r.slept == [retry.BASE_DELAY_S, retry.BASE_DELAY_S * 2], r.slept
    # a cancelled transaction whose every reason is a conflict is retried too, and a read is retried without any condition
    r2 = Rig([err("TransactionCanceledException", CancellationReasons=[{"Code": "TransactionConflict"}, {"Code": "None"}]), {"ok": 2}])
    assert retry.call_with_retry("GetItem", GET, **r2.kw()) == {"ok": 2} and len(r2.sent) == 2


@test
def test_jitter_is_full_and_capped():
    # full jitter: the delay is rng * cap, so it spans [0, cap]; the cap itself never passes MAX_DELAY_S however many attempts
    for rv in (0.0, 0.5, 1.0):
        r = Rig([err("ThrottlingException")] * 30 + [{"ok": 1}], rng_value=rv)
        retry.call_with_retry("GetItem", GET, **r.kw(max_attempts=31, deadline_s=1e9))
        assert all(0 <= d <= retry.MAX_DELAY_S for d in r.slept), r.slept
        assert max(r.slept) == rv * retry.MAX_DELAY_S, (rv, max(r.slept))
        assert r.slept[0] == rv * retry.BASE_DELAY_S, "the first delay is a fraction of the base, not of the cap"


@test
def test_attempts_are_bounded():
    r = Rig([err("ProvisionedThroughputExceededException")] * 50)
    try:
        retry.call_with_retry("GetItem", GET, **r.kw(deadline_s=1e9))
    except DdbError as e:
        assert e.code == "ProvisionedThroughputExceededException", "the LAST error is raised, got %s" % e
    else:
        raise AssertionError("an always-throttled call must raise")
    assert len(r.sent) == retry.MAX_ATTEMPTS, "sent %d, bound is %d" % (len(r.sent), retry.MAX_ATTEMPTS)
    assert len(r.slept) == retry.MAX_ATTEMPTS - 1, "one sleep between two sends, none after the last"


@test
def test_deadline_is_respected():
    # plenty of attempts, a short deadline: the loop stops on the deadline, and the total slept never passes it
    r = Rig([err("ThrottlingException")] * 50)
    try:
        retry.call_with_retry("GetItem", GET, **r.kw(max_attempts=50, deadline_s=0.2))
    except DdbError:
        pass
    else:
        raise AssertionError("must raise at the deadline")
    assert 0 < len(r.sent) < 50 and r.now <= 0.2 + 1e-9, (len(r.sent), r.now)
    # a slow call eats the budget: after one 6 s failure a delay that would pass a 6.01 s deadline is not started
    r2 = Rig([err("InternalServerError")] * 5, call_cost=6.0)
    try:
        retry.call_with_retry("GetItem", GET, **r2.kw(deadline_s=6.01))
    except DdbError:
        pass
    assert len(r2.sent) == 1 and r2.slept == [], (len(r2.sent), r2.slept)


@test
def test_non_retryable_errors_are_not_retried():
    for code in ("ValidationException", "ConditionalCheckFailedException", "IdempotentParameterMismatchException", "ResourceNotFoundException",
                 "AccessDeniedException", "SomeCodeNobodyListed"):
        r = Rig([err(code), {"ok": 1}])
        try:
            retry.call_with_retry("PutItem", COND_PUT, **r.kw())
        except DdbError as e:
            assert e.code == code
        else:
            raise AssertionError("%s must be raised" % code)
        assert len(r.sent) == 1 and r.slept == [], "%s: sent %d, slept %s" % (code, len(r.sent), r.slept)
    # a cancelled transaction with ONE failed condition is a business answer, not a conflict
    r = Rig([err("TransactionCanceledException", CancellationReasons=[{"Code": "None"}, {"Code": "ConditionalCheckFailed"}]), {"ok": 1}])
    try:
        retry.call_with_retry("GetItem", GET, **r.kw())
    except DdbError:
        pass
    assert len(r.sent) == 1


@test
def test_unsafe_write_is_not_retried():
    for label, op, payload in (("put without condition", "PutItem", PLAIN_PUT), ("update ADD without condition", "UpdateItem", ADD_UPDATE),
                               ("transaction without token or conditions", "TransactWriteItems", {"TransactItems": [{"Put": dict(PLAIN_PUT)}]}),
                               ("transaction with ONE unconditioned item", "TransactWriteItems",
                                {"TransactItems": [{"Put": dict(COND_PUT)}, {"Put": dict(PLAIN_PUT)}]}),
                               ("delete without condition", "DeleteItem", GET)):
        r = Rig([err("InternalServerError"), {"ok": 1}])
        try:
            retry.call_with_retry(op, payload, **r.kw())
        except DdbError as e:
            assert e.code == "InternalServerError", label
        else:
            raise AssertionError("%s: the first error must surface" % label)
        assert len(r.sent) == 1 and r.slept == [], "%s: retried (sent %d)" % (label, len(r.sent))
    # the same writes ARE retried once they carry what makes a retry safe
    safe = (("put with a condition", "PutItem", COND_PUT, False), ("update with idempotent=True", "UpdateItem", ADD_UPDATE, True),
            ("transaction with a token", "TransactWriteItems", {"TransactItems": [{"Put": dict(PLAIN_PUT)}], "ClientRequestToken": "tok-1"}, False),
            ("transaction with every item conditioned", "TransactWriteItems", {"TransactItems": [{"Put": dict(COND_PUT)}, {"Update": dict(COND_PUT)}]}, False))
    for label, op, payload, idem in safe:
        r = Rig([err("InternalServerError"), {"ok": 1}])
        assert retry.call_with_retry(op, payload, idempotent=idem, **r.kw()) == {"ok": 1}, label
        assert len(r.sent) == 2, "%s: not retried" % label
    # a batch write is only ever re-driven through batch_write_all (it declares idempotency); a bare call without the declaration is refused a retry
    r = Rig([err("InternalServerError"), {"ok": 1}])
    try:
        retry.call_with_retry("BatchWriteItem", {"RequestItems": {"t": [{"PutRequest": {"Item": {}}}]}}, **r.kw())
    except DdbError:
        pass
    assert len(r.sent) == 1


def put_req(i):
    return {"PutRequest": {"Item": {"PK": {"S": "k%d" % i}}}}


@test
def test_unprocessed_items_are_redriven_not_dropped():
    items = [put_req(i) for i in range(3)]
    r = Rig([{"UnprocessedItems": {"t": items[1:]}}, {"UnprocessedItems": {"t": items[2:]}}, {"UnprocessedItems": {}}])
    rounds = retry.batch_write_all({"t": items}, **r.kw())
    assert rounds == 3 and len(r.sent) == 3, (rounds, len(r.sent))
    assert r.sent[0][1]["RequestItems"] == {"t": items}
    assert r.sent[1][1]["RequestItems"] == {"t": items[1:]}, "round 2 must carry exactly the leftover of round 1"
    assert r.sent[2][1]["RequestItems"] == {"t": items[2:]}
    # work that never gets accepted raises with exactly what is left; it is never reported as done
    r = Rig([{"UnprocessedItems": {"t": items[:2]}}] * 50)
    try:
        retry.batch_write_all({"t": items}, **r.kw(deadline_s=1e9))
    except retry.UnprocessedRemaining as e:
        assert e.remaining == {"t": items[:2]} and e.rounds == retry.MAX_ATTEMPTS, (e.remaining, e.rounds)
    else:
        raise AssertionError("a batch that stays unprocessed must raise")
    assert len(r.sent) == retry.MAX_ATTEMPTS
    # a throttled batch call is retried (the batch declares idempotency) and the leftover is still re-driven
    r = Rig([err("ProvisionedThroughputExceededException"), {"UnprocessedItems": {"t": items[1:]}}, {}])
    assert retry.batch_write_all({"t": items}, **r.kw()) == 2 and len(r.sent) == 3


@test
def test_unprocessed_keys_are_redriven_and_responses_merged():
    k = [{"PK": {"S": "k%d" % i}} for i in range(3)]
    r = Rig([{"Responses": {"t": [{"PK": k[0]["PK"]}]}, "UnprocessedKeys": {"t": {"Keys": k[1:]}}},
             {"Responses": {"t": [{"PK": k[1]["PK"]}]}, "UnprocessedKeys": {"t": {"Keys": k[2:]}}},
             {"Responses": {"t": [{"PK": k[2]["PK"]}]}, "UnprocessedKeys": {}}])
    got = retry.batch_get_all({"t": {"Keys": k}}, **r.kw())
    assert [x["PK"]["S"] for x in got["t"]] == ["k0", "k1", "k2"], got
    assert r.sent[1][1]["RequestItems"] == {"t": {"Keys": k[1:]}} and r.sent[2][1]["RequestItems"] == {"t": {"Keys": k[2:]}}
    r = Rig([{"Responses": {}, "UnprocessedKeys": {"t": {"Keys": k}}}] * 50)
    try:
        retry.batch_get_all({"t": {"Keys": k}}, **r.kw(deadline_s=1e9))
    except retry.UnprocessedRemaining as e:
        assert e.remaining == {"t": {"Keys": k}}
    else:
        raise AssertionError("unprocessed keys that never clear must raise")


@test
def test_policy_constants_are_bounded():
    assert 2 <= retry.MAX_ATTEMPTS <= 10, retry.MAX_ATTEMPTS
    assert 0 < retry.BASE_DELAY_S <= retry.MAX_DELAY_S <= 30, (retry.BASE_DELAY_S, retry.MAX_DELAY_S)
    assert retry.MAX_DELAY_S <= retry.TOTAL_DEADLINE_S <= 120, retry.TOTAL_DEADLINE_S
    assert not (retry.RETRYABLE & retry.NEVER_RETRY), "a code cannot be both"
    for c in ("ConditionalCheckFailedException", "ValidationException", "IdempotentParameterMismatchException"):
        assert c in retry.NEVER_RETRY and not retry.is_retryable(err(c)), c
    for c in ("ThrottlingException", "ProvisionedThroughputExceededException", "InternalServerError"):
        assert c in retry.RETRYABLE and retry.is_retryable(err(c)), c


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
        try:
            fn()
            print("PASS %s" % fn.__name__)
        except Exception as e:  # a failing test is reported with its reason, never retried
            bad += 1
            print("FAIL %s: %s: %s" % (fn.__name__, type(e).__name__, e))
    print("retry: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
