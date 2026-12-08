"""retry.py - the client's retry contract, python3 standard library only. EMULATOR ONLY (it sends through ddb.call).

    call_with_retry("Query", {...})              -> response dict, retried per the contract below
    batch_write_all({table: [PutRequest, ...]})  -> re-drives UnprocessedItems until none is left, or raises UnprocessedRemaining
    batch_get_all({table: {"Keys": [...]}})      -> re-drives UnprocessedKeys and merges every page of Responses

THE CONTRACT (the numbers are the constants below; the static check reads them and refuses unbounded ones):
  retried          RETRYABLE codes: throttling, provisioned throughput exceeded, internal server error, service unavailable, and a cancelled
                   transaction whose every reason is a conflict / throttle (TransactionCanceledException with TransactionConflict etc.)
  never retried    NEVER_RETRY codes: validation, conditional check failed, idempotent-parameter mismatch, not found, in use, access denied;
                   an unknown code is never retried either (the list of retryable codes is closed, not "everything else")
  backoff          capped exponential with FULL jitter: sleep = random(0, min(MAX_DELAY_S, BASE_DELAY_S * 2**(attempt-1)))
  bounds           at most MAX_ATTEMPTS sends, and a retry is not started if elapsed + its sleep would pass TOTAL_DEADLINE_S
  writes           a write (Put/Update/Delete/TransactWrite/BatchWrite) is retried ONLY when a retry cannot apply it twice by construction:
                   the request carries a ClientRequestToken, or a ConditionExpression (every item of a transaction), or the caller declares
                   idempotent=True (a full-item put or delete keyed by its own key). Otherwise the first error is raised untouched.
                   A condition's PRESENCE is necessary, not sufficient: the caller owns a condition that fails after the first application
                   (a version check). This module cannot judge it.
  batches          a batch call that returns UnprocessedItems / UnprocessedKeys is a success of the HTTP call and a partial result of the
                   work: the leftover is sent again (same backoff, same bounds); what is still left at the end raises, it is never dropped.
Time and randomness are injected (sleep, clock, rng) so a test drives an exact error sequence without waiting.
Transport errors (connection reset, timeout) are NOT classified here: ddb.call raises them as they are and they are not retried.
"""
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ddb  # noqa: E402
from ddb import DdbError  # noqa: E402

MAX_ATTEMPTS = 5
BASE_DELAY_S = 0.05
MAX_DELAY_S = 2.0
TOTAL_DEADLINE_S = 10.0

RETRYABLE = frozenset({"ThrottlingException", "ProvisionedThroughputExceededException", "RequestLimitExceeded", "InternalServerError", "ServiceUnavailable",
                       "TransactionInProgressException"})
NEVER_RETRY = frozenset({"ValidationException", "ConditionalCheckFailedException", "IdempotentParameterMismatchException", "ResourceNotFoundException",
                         "ResourceInUseException", "AccessDeniedException", "ItemCollectionSizeLimitExceededException", "SerializationException"})
CONFLICT_REASONS = frozenset({"TransactionConflict", "ThrottlingError", "ProvisionedThroughputExceeded", "None"})
WRITE_OPS = frozenset({"PutItem", "UpdateItem", "DeleteItem", "TransactWriteItems", "BatchWriteItem"})


class UnprocessedRemaining(Exception):
    """A batch still had unprocessed work after the bounded re-drive. `remaining` is exactly what was never accepted."""
    def __init__(self, remaining, rounds):
        super().__init__("%d rounds left unprocessed work: %s" % (rounds, sorted(remaining)))
        self.remaining, self.rounds = remaining, rounds


def is_retryable(err):
    """True only for a code on the closed RETRYABLE list; a cancelled transaction only when every reason is a conflict or a throttle."""
    if err.code in NEVER_RETRY:
        return False
    if err.code == "TransactionCanceledException":
        reasons = [r.get("Code", "None") for r in (err.body or {}).get("CancellationReasons", [])]
        return bool(reasons) and all(c in CONFLICT_REASONS for c in reasons)
    return err.code in RETRYABLE


def _items_of(op, payload):
    return [next(iter(t.values())) for t in payload.get("TransactItems", [])] if op == "TransactWriteItems" else []


def write_is_retry_safe(op, payload, idempotent=False):
    if op not in WRITE_OPS:
        return True
    if idempotent or "ClientRequestToken" in payload:
        return True
    if op == "TransactWriteItems":
        items = _items_of(op, payload)
        return bool(items) and all("ConditionExpression" in i for i in items)
    return op != "BatchWriteItem" and "ConditionExpression" in payload


def _pause(attempt, started, deadline_s, sleep, clock, rng):
    """False when the next retry would pass the deadline; else sleeps one full-jitter delay and returns True."""
    delay = rng() * min(MAX_DELAY_S, BASE_DELAY_S * 2 ** (attempt - 1))
    if clock() - started + delay > deadline_s:
        return False
    sleep(delay)
    return True


def call_with_retry(op, payload, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                    idempotent=False, max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S):
    send = send or ddb.call
    started, attempt = clock(), 0
    while True:
        attempt += 1
        try:
            return send(op, payload, endpoint)
        except DdbError as e:
            if not is_retryable(e) or not write_is_retry_safe(op, payload, idempotent):
                raise
            if attempt >= max_attempts or not _pause(attempt, started, deadline_s, sleep, clock, rng):
                raise


def batch_write_all(request_items, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                    max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S):
    """BatchWriteItem of PutRequest / DeleteRequest entries (idempotent by key: declared so), at most 25 per call (the caller chunks)."""
    pending, started, rounds = request_items, clock(), 0
    while True:
        rounds += 1
        out = call_with_retry("BatchWriteItem", {"RequestItems": pending}, endpoint=endpoint, send=send, sleep=sleep, clock=clock, rng=rng,
                              idempotent=True, max_attempts=max_attempts, deadline_s=deadline_s)
        pending = {t: v for t, v in (out.get("UnprocessedItems") or {}).items() if v}
        if not pending:
            return rounds
        if rounds >= max_attempts or not _pause(rounds, started, deadline_s, sleep, clock, rng):
            raise UnprocessedRemaining(pending, rounds)


def batch_get_all(request_items, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                  max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S):
    """BatchGetItem; returns {table: [items]} merged over every round, re-driving UnprocessedKeys."""
    pending, started, rounds, got = request_items, clock(), 0, {}
    while True:
        rounds += 1
        out = call_with_retry("BatchGetItem", {"RequestItems": pending}, endpoint=endpoint, send=send, sleep=sleep, clock=clock, rng=rng,
                              max_attempts=max_attempts, deadline_s=deadline_s)
        for t, items in (out.get("Responses") or {}).items():
            got.setdefault(t, []).extend(items)
        pending = {t: v for t, v in (out.get("UnprocessedKeys") or {}).items() if v.get("Keys")}
        if not pending:
            return got
        if rounds >= max_attempts or not _pause(rounds, started, deadline_s, sleep, clock, rng):
            raise UnprocessedRemaining(pending, rounds)
