#!/usr/bin/env python3
"""dynamodb-retry-test.py [--list | --only TEST]: the retry contract of dynamodb/bootstrap/retry.py by FAULT INJECTION at the client boundary.

Hermetic: no emulator, no network, no real sleep. `send` is a scripted fake that returns or raises a fixed sequence; sleep, clock and the
random source are injected, so every delay is exact and the whole file runs in milliseconds. What this proves is the CLIENT's decision
(retry or not, how often, how long, what is re-driven); it proves nothing about how the service throttles (README, "True only in the service").
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "dynamodb", "bootstrap"))
import ddb  # noqa: E402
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
        self.timeouts = []

    def send(self, op, payload, endpoint=None, timeout=None):
        self.sent.append((op, payload))
        self.timeouts.append(timeout)
        if timeout is not None and self.call_cost > timeout:   # a transport that honours its timeout gives up when the timeout passes
            self.now += timeout
            raise TimeoutError("injected: no answer within %.3f s" % timeout)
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
    r = Rig([err("ThrottlingException"), err("ProvisionedThroughputExceededException"), {"ok": 1}])
    assert retry.call_with_retry("PutItem", COND_PUT, **r.kw()) == {"ok": 1}
    assert len(r.sent) == 3, "two failures then a success are three sends, got %d" % len(r.sent)
    # rng = 1.0 -> the delay is the cap of the attempt: BASE * 2**(attempt-1)
    assert r.slept == [retry.BASE_DELAY_S, retry.BASE_DELAY_S * 2], r.slept
    # a read is retried after an ambiguous error without any condition
    r2 = Rig([err("InternalServerError"), {"ok": 2}])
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
    # a slow call eats the budget: after one 4 s failure a delay that would pass a 4.01 s deadline is not started
    r2 = Rig([err("InternalServerError")] * 5, call_cost=4.0)
    try:
        retry.call_with_retry("GetItem", GET, **r2.kw(deadline_s=4.01))
    except DdbError:
        pass
    assert len(r2.sent) == 1 and r2.slept == [], (len(r2.sent), r2.slept)


@test
def test_non_retryable_errors_are_not_retried():
    for code in ("ValidationException", "ConditionalCheckFailedException", "IdempotentParameterMismatchException", "ResourceNotFoundException",
                 "AccessDeniedException", "SomeCodeNobodyListed"):
        r = Rig([err(code), {"ok": 1}])
        try:
            retry.call_with_retry("GetItem", GET, **r.kw())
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


TXN_TOKEN = {"TransactItems": [{"Put": dict(PLAIN_PUT)}], "ClientRequestToken": "tok-1"}
TXN_PLAIN = {"TransactItems": [{"Put": dict(PLAIN_PUT)}]}
TXN_COND = {"TransactItems": [{"Put": dict(COND_PUT)}, {"Update": dict(COND_PUT)}]}
COND_ADD = dict(ADD_UPDATE, ConditionExpression="attribute_exists(PK)")
BATCH_BARE = {"RequestItems": {"t": [{"PutRequest": {"Item": {}}}]}}


@test
def test_write_retry_matrix_by_what_the_error_says():
    # (label, op, payload, idempotent, error code, sends expected). A throttling-class error means the request was NOT applied: any write may retry.
    # An ambiguous error (500, 503) may have landed: a write retries only with a client token or idempotent=True; a condition alone is NOT enough.
    M = (("plain put, throttled", "PutItem", PLAIN_PUT, False, "ThrottlingException", 2),
         ("ADD update, throughput exceeded", "UpdateItem", ADD_UPDATE, False, "ProvisionedThroughputExceededException", 2),
         ("batch write, throttled", "BatchWriteItem", BATCH_BARE, False, "ThrottlingException", 2),
         ("plain put, 500", "PutItem", PLAIN_PUT, False, "InternalServerError", 1),
         ("conditional put, 500", "PutItem", COND_PUT, False, "InternalServerError", 1),
         ("attribute_exists + ADD update, 500", "UpdateItem", COND_ADD, False, "InternalServerError", 1),
         ("conditional delete, 503", "DeleteItem", dict(GET, ConditionExpression="attribute_exists(PK)"), False, "ServiceUnavailable", 1),
         ("every transaction item conditioned, 500", "TransactWriteItems", TXN_COND, False, "InternalServerError", 1),
         ("transaction without token, 500", "TransactWriteItems", TXN_PLAIN, False, "InternalServerError", 1),
         ("bare batch write, 500", "BatchWriteItem", BATCH_BARE, False, "InternalServerError", 1),
         ("transaction with a client token, 500", "TransactWriteItems", TXN_TOKEN, False, "InternalServerError", 2),
         ("put declared idempotent, 500", "PutItem", PLAIN_PUT, True, "InternalServerError", 2),
         ("ADD update declared idempotent, 503", "UpdateItem", ADD_UPDATE, True, "ServiceUnavailable", 2),
         ("transaction without token, cancelled by a conflict", "TransactWriteItems", TXN_PLAIN, False, "CONFLICT", 2),
         ("read, 500", "GetItem", GET, False, "InternalServerError", 2))
    for label, op, payload, idem, code, want in M:
        e = err("TransactionCanceledException", CancellationReasons=[{"Code": "TransactionConflict"}]) if code == "CONFLICT" else err(code)
        r = Rig([e, {"ok": 1}])
        try:
            retry.call_with_retry(op, payload, idempotent=idem, **r.kw())
        except DdbError as x:
            assert want == 1 and x.code == e.code, "%s: unexpected error %s" % (label, x)
        assert len(r.sent) == want, "%s: sent %d, expected %d" % (label, len(r.sent), want)


@test
def test_cancelled_transaction_is_retried_only_for_a_known_retryable_cause():
    C = lambda *codes: err("TransactionCanceledException", CancellationReasons=[{"Code": c} for c in codes])  # noqa: E731
    for label, e, want in (("all None (no cause named)", C("None", "None"), 1), ("no reasons at all", err("TransactionCanceledException"), 1),
                           ("a failed condition beside a conflict", C("ConditionalCheckFailed", "TransactionConflict"), 1),
                           ("a failed condition", C("None", "ConditionalCheckFailed"), 1),
                           ("a conflict beside None", C("None", "TransactionConflict"), 2), ("a throttle", C("ThrottlingError"), 2)):
        r = Rig([e, {"ok": 1}])
        try:
            retry.call_with_retry("TransactWriteItems", TXN_PLAIN, **r.kw())
        except DdbError:
            pass
        assert len(r.sent) == want, "%s: sent %d, expected %d" % (label, len(r.sent), want)


@test
def test_one_call_has_one_budget_across_batch_rounds():
    items = [put_req(i) for i in range(2)]
    left = {"UnprocessedItems": {"t": items}}
    # attempts: throttles and leftover rounds draw on ONE pool of MAX_ATTEMPTS sends
    r = Rig([err("ThrottlingException"), left, err("ThrottlingException"), left, err("ThrottlingException"), left, left, left, left, left, left, left])
    try:
        retry.batch_write_all({"t": items}, **r.kw(deadline_s=1e9))
    except (DdbError, retry.UnprocessedRemaining):
        pass
    else:
        raise AssertionError("must give up")
    assert len(r.sent) <= retry.MAX_ATTEMPTS, "one call, %d sends against a bound of %d" % (len(r.sent), retry.MAX_ATTEMPTS)
    # deadline: elapsed time (sleeps and slow calls) of the WHOLE call stays under the one deadline
    r = Rig([err("ThrottlingException"), left] * 40, call_cost=0.05)
    try:
        retry.batch_write_all({"t": items}, **r.kw(max_attempts=50, deadline_s=0.5))
    except (DdbError, retry.UnprocessedRemaining):
        pass
    assert r.now <= 0.5 + 1e-9 + 0.05, "elapsed %.3f against a deadline of 0.5" % r.now
    r = Rig([err("ThrottlingException")] * 4 + [{"ok": 1}], rng_value=1.0)
    retry.call_with_retry("GetItem", GET, **r.kw(max_attempts=5, deadline_s=1e9))
    assert len(r.sent) == 5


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
def test_one_slow_send_cannot_overshoot_the_deadline():
    # three sends of 1.2 s against a 3.0 s deadline: the third would end at 3.6 s unless it is bounded by what is left of the budget (0.6 s)
    r = Rig([err("InternalServerError")] * 5, call_cost=1.2, rng_value=0.0)
    try:
        retry.call_with_retry("GetItem", GET, **r.kw(max_attempts=5, deadline_s=3.0))
    except (DdbError, TimeoutError):
        pass
    else:
        raise AssertionError("must give up")
    assert r.now <= 3.0 + retry.DEADLINE_OVERSHOOT_S + 1e-9, "elapsed %.3f against a 3.0 s deadline (stated bound +%.3f)" % (r.now, retry.DEADLINE_OVERSHOOT_S)
    # every attempt carries min(ATTEMPT_TIMEOUT_S, remaining) as its transport timeout
    assert all(t is not None and 0 < t <= retry.ATTEMPT_TIMEOUT_S for t in r.timeouts), r.timeouts
    # (the transport's own timeout is retried now, so a floor-sized attempt can follow the 0.6 s one)
    assert r.timeouts[0] == 3.0 and abs(r.timeouts[2] - 0.6) < 1e-9 and r.timeouts == sorted(r.timeouts, reverse=True), r.timeouts
    # the configured attempt timeout caps it when the budget is large
    big = Rig([{}])
    retry.call_with_retry("GetItem", GET, **big.kw(deadline_s=100.0))
    assert big.timeouts == [retry.ATTEMPT_TIMEOUT_S], big.timeouts
    # the sleep before a retry never passes what is left of the budget
    r3 = Rig([err("InternalServerError")] * 5, call_cost=2.98, rng_value=1.0)
    try:
        retry.call_with_retry("GetItem", GET, **r3.kw(max_attempts=5, deadline_s=3.0))
    except DdbError:
        pass
    assert r3.slept == [] and r3.now <= 3.0 + 1e-9, (r3.slept, r3.now)


@test
def test_the_per_send_timeout_floor_and_a_spent_budget():
    """The code does NOT refuse a send when the budget is spent: it sends once more with the floor (DEADLINE_OVERSHOOT_S), the stated overshoot of the bound."""
    assert retry.DEADLINE_OVERSHOOT_S == 0.05
    # a send started with almost no budget (0.01 s left) carries exactly the floor, not 0.01
    r = Rig([{}])
    retry.call_with_retry("GetItem", GET, **r.kw(deadline_s=0.01))
    assert r.timeouts == [retry.DEADLINE_OVERSHOOT_S], r.timeouts
    # a budget already spent (2 s past a 1 s deadline) still sends, once, with exactly the floor: never a zero or negative timeout
    r2 = Rig([{}])
    b = retry.Budget(lambda: r2.now, retry.MAX_ATTEMPTS, 1.0)
    r2.now = 3.0
    assert retry.call_with_retry("GetItem", GET, budget=b, **r2.kw()) == {}
    assert r2.timeouts == [retry.DEADLINE_OVERSHOOT_S] and len(r2.sent) == 1, (r2.timeouts, len(r2.sent))
    # exactly spent (left == 0) is the floor too; a roomy budget is capped by ATTEMPT_TIMEOUT_S, a middling one passes through unchanged
    for deadline, want in ((0.0, retry.DEADLINE_OVERSHOOT_S), (2.0, 2.0), (50.0, retry.ATTEMPT_TIMEOUT_S)):
        rr = Rig([{}])
        retry.call_with_retry("GetItem", GET, **rr.kw(deadline_s=deadline))
        assert rr.timeouts == [want], (deadline, rr.timeouts)
    # and a spent budget that then fails retries nothing: one send, then the end of the budget is reported
    r3 = Rig([err("InternalServerError")] * 3)
    b3 = retry.Budget(lambda: r3.now, retry.MAX_ATTEMPTS, 1.0)
    r3.now = 3.0
    e = raises(retry.BudgetExhausted, lambda: retry.call_with_retry("GetItem", GET, budget=b3, **r3.kw()))
    assert len(r3.sent) == 1 and r3.slept == [] and e.attempts == 1, (len(r3.sent), r3.slept, e.attempts)


def raises(cls, fn):
    try:
        fn()
    except cls as e:
        return e
    raise AssertionError("expected %s" % cls.__name__)


@test
def test_the_end_of_the_budget_says_so_and_keeps_the_last_error_as_the_cause():
    boom = err("ThrottlingException")
    # attempts run out
    r = Rig([boom] * 50)
    e = raises(retry.BudgetExhausted, lambda: retry.call_with_retry("GetItem", GET, **r.kw(deadline_s=1e9)))
    assert isinstance(e, DdbError) and e.code == "ThrottlingException", "a caller that matched DdbError or the code still works"
    assert "ran out of budget after %d attempt(s)" % retry.MAX_ATTEMPTS in str(e) and "GetItem" in str(e) and e.attempts == retry.MAX_ATTEMPTS, str(e)
    assert e.__cause__ is boom and e.last is boom and e.ambiguous is False, "a throttle proves the request was not applied"
    # the deadline runs out
    r2 = Rig([err("InternalServerError")] * 50)
    e2 = raises(retry.BudgetExhausted, lambda: retry.call_with_retry("PutItem", PLAIN_PUT, **r2.kw(max_attempts=50, deadline_s=0.2, idempotent=True)))
    assert e2.attempts == len(r2.sent) < 50 and "ran out of budget" in str(e2) and e2.code == "InternalServerError" and e2.ambiguous is True, (str(e2), e2.ambiguous)
    # an error that is never retried is raised as it is, never as a budget end; so is a write that may not be repeated
    for code in ("ValidationException", "ConditionalCheckFailedException"):
        e3 = raises(DdbError, lambda: retry.call_with_retry("GetItem", GET, **Rig([err(code)]).kw()))
        assert type(e3) is DdbError and e3.code == code, type(e3)
    e4 = raises(DdbError, lambda: retry.call_with_retry("PutItem", PLAIN_PUT, **Rig([err("InternalServerError")]).kw()))
    assert type(e4) is DdbError, type(e4)
    # a batch that cannot finish still raises UnprocessedRemaining (its own contract), not a budget end
    items = [put_req(1)]
    rb = Rig([{"UnprocessedItems": {"t": items}}] * 50)
    raises(retry.UnprocessedRemaining, lambda: retry.batch_write_all({"t": items}, **rb.kw()))


TRANSPORT_FAULTS = (("socket.timeout", ddb.socket.timeout("timed out")), ("TimeoutError", TimeoutError("timed out")),
                    ("URLError refused", ddb.urllib.error.URLError(ConnectionRefusedError(111, "refused"))), ("connection reset", ConnectionResetError(104, "reset")))


@test
def test_a_transport_error_is_ambiguous_like_a_500():
    for label, fault in TRANSPORT_FAULTS:
        # a read repeats it and succeeds
        r = Rig([fault, {"Item": {}}])
        assert retry.call_with_retry("GetItem", GET, **r.kw()) == {"Item": {}} and len(r.sent) == 2, label
        # a write that may not be repeated raises the first transport error untouched, after ONE send
        for op, payload in (("PutItem", PLAIN_PUT), ("UpdateItem", ADD_UPDATE), ("PutItem", COND_PUT)):
            w = Rig([fault, {}])
            got = raises(type(fault), lambda: retry.call_with_retry(op, payload, **w.kw()))
            assert got is fault and len(w.sent) == 1 and w.slept == [], (label, op, len(w.sent))
        # with a token, or declared idempotent, it repeats
        t = Rig([fault, {}])
        retry.call_with_retry("TransactWriteItems", {"TransactItems": [], "ClientRequestToken": "tok"}, **t.kw())
        assert len(t.sent) == 2, label
        i = Rig([fault, {}])
        retry.call_with_retry("PutItem", PLAIN_PUT, **i.kw(idempotent=True))
        assert len(i.sent) == 2, label
        # forever: the end of the budget, naming the transport error as the cause, ambiguous
        f = Rig([fault] * 50)
        e = raises(retry.BudgetExhausted, lambda: retry.call_with_retry("PutItem", PLAIN_PUT, **f.kw(idempotent=True)))
        assert e.__cause__ is fault and e.ambiguous is True and e.attempts == retry.MAX_ATTEMPTS and e.code == type(fault).__name__ and "ran out of budget" in str(e), label
    # an unrelated exception is not a transport error: it surfaces untouched, after one send
    for odd in (ValueError("nope"), KeyError("k"), RuntimeError("x")):
        o = Rig([odd, {}])
        got = raises(type(odd), lambda: retry.call_with_retry("GetItem", GET, **o.kw()))
        assert got is odd and len(o.sent) == 1, type(odd)


@test
def test_policy_constants_are_bounded():
    assert 2 <= retry.MAX_ATTEMPTS <= 10, retry.MAX_ATTEMPTS
    assert 0 < retry.BASE_DELAY_S <= retry.MAX_DELAY_S <= 30, (retry.BASE_DELAY_S, retry.MAX_DELAY_S)
    assert retry.MAX_DELAY_S <= retry.TOTAL_DEADLINE_S <= 120, retry.TOTAL_DEADLINE_S
    assert 0 < retry.DEADLINE_OVERSHOOT_S <= 1 and retry.DEADLINE_OVERSHOOT_S <= retry.ATTEMPT_TIMEOUT_S <= retry.TOTAL_DEADLINE_S, (retry.DEADLINE_OVERSHOOT_S, retry.ATTEMPT_TIMEOUT_S)
    assert not (retry.RETRYABLE & retry.NEVER_RETRY), "a code cannot be both"
    assert retry.NOT_APPLIED <= retry.RETRYABLE, "a not-applied code is a retryable one"
    for c in ("ConditionalCheckFailedException", "ValidationException", "IdempotentParameterMismatchException"):
        assert c in retry.NEVER_RETRY and not retry.is_retryable(err(c)), c
    for c in ("ThrottlingException", "ProvisionedThroughputExceededException", "InternalServerError"):
        assert c in retry.RETRYABLE and retry.is_retryable(err(c)), c


@test
def test_every_operation_that_is_not_a_known_read_is_a_write_for_the_retry_contract():
    """The list that is closed is the list of READS: a write nobody listed (CreateTable, UpdateTable, UpdateTimeToLive, a statement, a future operation) must not be
    repeated after an uncertain outcome as if it were a read."""
    fault = TRANSPORT_FAULTS[0][1]
    for op in ("CreateTable", "UpdateTable", "UpdateTimeToLive", "UpdateContinuousBackups", "DeleteTable", "ExecuteStatement", "BatchExecuteStatement", "ExecuteTransaction",
               "RestoreTableFromBackup", "PutResourcePolicy", "SomethingNew", "PutItem", "BatchWriteItem"):
        assert retry.transport_retry_safe(op, {}) is False, op
        w = Rig([fault, {}])
        got = raises(type(fault), lambda: retry.call_with_retry(op, {"TableName": "t"}, **w.kw()))
        assert got is fault and len(w.sent) == 1, op                 # ONE send, the first error untouched
        a = Rig([DdbError("InternalServerError", "x", {}), {}])
        raises(DdbError, lambda: retry.call_with_retry(op, {"TableName": "t"}, **a.kw()))
        assert len(a.sent) == 1, op                                    # an ambiguous 500 is not repeated either
        t = Rig([DdbError("ThrottlingException", "x", {}), {}])        # a throttle proves it was not applied: it may repeat
        retry.call_with_retry(op, {"TableName": "t"}, **t.kw())
        assert len(t.sent) == 2, op
    for op in ("DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem", "Query", "BatchGetItem"):
        assert retry.transport_retry_safe(op, {}) is True, op
    assert retry.transport_retry_safe("CreateTable", {}, idempotent=True) is True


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
            if os.environ.get("DDB_TEST_FAILFAST"):   # the selftest's mutant runs only need the first red test
                break
    print("retry: %d ok, %d failed" % (len(run) - bad, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
