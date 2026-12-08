"""retry.py - the client's retry contract, python3 standard library only. EMULATOR ONLY (it sends through ddb.call).

    call_with_retry("Query", {...})              -> response dict, retried per the contract below
    batch_write_all({table: [PutRequest, ...]})  -> re-drives UnprocessedItems until none is left, or raises UnprocessedRemaining
    batch_get_all({table: {"Keys": [...]}})      -> re-drives UnprocessedKeys and merges every page of Responses

THE CONTRACT (the numbers are the constants below; the static check reads them and refuses unbounded ones):
  retried          RETRYABLE codes: throttling, provisioned throughput exceeded, internal server error, service unavailable, and a cancelled
                   transaction with at least one reason code and every reason code a conflict / throttle (all-None or a failed condition: never)
  never retried    NEVER_RETRY codes: validation, conditional check failed, idempotent-parameter mismatch, not found, in use, access denied;
                   an unknown code is never retried either (the list of retryable codes is closed, not "everything else")
  backoff          capped exponential with FULL jitter: sleep = random(0, min(MAX_DELAY_S, BASE_DELAY_S * 2**(attempt-1)))
  bounds           at most MAX_ATTEMPTS sends, and a retry is not started if elapsed + its sleep would pass TOTAL_DEADLINE_S. ONE call has ONE budget:
                   a batch re-drive shares the attempts and the deadline of its first send (a Budget), it does not start a new one per round.
  deadline bound   EVERY send carries a transport timeout of min(ATTEMPT_TIMEOUT_S, what is left of the call's deadline), floored at DEADLINE_OVERSHOOT_S
                   (urllib applies it to the connect and to each socket read). So a call ends no later than TOTAL_DEADLINE_S + DEADLINE_OVERSHOOT_S, provided
                   the transport honours its timeout: a stated bound, tested on the injected clock. It is a per-socket-operation timeout, not a wall-clock cap:
                   a server that trickles bytes inside the timeout can still stretch one send. A sleep that would pass the deadline is not started.
  writes           a write (every operation that is not a known read: Put/Update/Delete/TransactWrite/BatchWrite/CreateTable/UpdateTable/...) is retried by what the ERROR says. A throttling-class error (NOT_APPLIED:
                   throttling, throughput exceeded, a transaction cancelled by a conflict) means the request was not applied: any write may retry.
                   An ambiguous error (500, 503, in-progress) may have landed: the write retries ONLY with a ClientRequestToken or when the caller
                   declares idempotent=True (a full-item put/delete by key, or a conditional write whose caller resolves a later conditional-check
                   failure). A condition ALONE is not enough: `attribute_exists` + ADD applies twice. Otherwise the first error is raised untouched.
  batches          a batch call that returns UnprocessedItems / UnprocessedKeys is a success of the HTTP call and a partial result of the
                   work: the leftover is sent again (same backoff, same bounds); what is still left at the end raises, it is never dropped.
  transport        a TRANSPORT error (connection refused / reset, socket timeout, URLError, a broken HTTP exchange) is AMBIGUOUS, like a 500: the request may
                   have landed. A read retries it; a write retries it ONLY with a ClientRequestToken or idempotent=True, otherwise the first error is raised untouched.
  budget end       when the attempts or the deadline run out on a retryable error (service or transport), BudgetExhausted is raised: a DdbError (so a caller that
                   matched DdbError, or the code of the last error, still works) whose message says the call ran out of budget after N attempts, with the last error
                   as its __cause__ (`.last`) and `.ambiguous` telling whether that write may have landed. An error that is never retried is raised as it is.
Time and randomness are injected (sleep, clock, rng) so a test drives an exact error sequence without waiting.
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
ATTEMPT_TIMEOUT_S = 5.0
DEADLINE_OVERSHOOT_S = 0.05

RETRYABLE = frozenset({"ThrottlingException", "ProvisionedThroughputExceededException", "RequestLimitExceeded", "InternalServerError", "ServiceUnavailable",
                       "TransactionInProgressException"})
NEVER_RETRY = frozenset({"ValidationException", "ConditionalCheckFailedException", "IdempotentParameterMismatchException", "ResourceNotFoundException",
                         "ResourceInUseException", "AccessDeniedException", "ItemCollectionSizeLimitExceededException", "SerializationException"})
CONFLICT_REASONS = frozenset({"TransactionConflict", "ThrottlingError", "ProvisionedThroughputExceeded"})
NOT_APPLIED = frozenset({"ThrottlingException", "ProvisionedThroughputExceededException", "RequestLimitExceeded"})
READ_OPS = frozenset({"DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem", "Query", "BatchGetItem", "TransactGetItems", "ListTables"})


class _EveryOpButARead:
    """The CLOSED list is the list of READS: any other operation (CreateTable, UpdateTable, UpdateTimeToLive, a statement, a name nobody listed) is a write
    and is retried after an uncertain outcome only by the rules above. A list of writes would let a write it forgot be retried as if it were a read."""
    def __contains__(self, op):
        return op not in READ_OPS


WRITE_OPS = _EveryOpButARead()
TRANSPORT_ERRORS = ddb.TRANSPORT_ERRORS   # what ddb.call raises when the HTTP exchange itself fails (an HTTP error status is a DdbError, not one of these)


class UnprocessedRemaining(Exception):
    """A batch still had unprocessed work after the bounded re-drive. `remaining` is exactly what was never accepted."""
    def __init__(self, remaining, rounds):
        super().__init__("%d rounds left unprocessed work: %s" % (rounds, sorted(remaining)))
        self.remaining, self.rounds = remaining, rounds


class BudgetExhausted(DdbError):
    """The call ran out of attempts or deadline on a retryable error. It IS a DdbError (code and body of the last error, or the transport error's class name),
    so a caller that handles DdbError keeps working; `last` is the last error (also the __cause__), `ambiguous` is true when that request may have landed."""
    def __init__(self, op, last, attempts, elapsed_s, ambiguous):
        service = isinstance(last, DdbError)
        super().__init__(last.code if service else type(last).__name__,
                         "%s ran out of budget after %d attempt(s) in %.2fs; last error: %s" % (op, attempts, elapsed_s, last), last.body if service else {})
        self.op, self.attempts, self.last, self.ambiguous = op, attempts, last, ambiguous


class Budget:
    """The attempts and the deadline of ONE logical call, shared by every send of it (retries and batch re-drive rounds)."""
    def __init__(self, clock, max_attempts, deadline_s):
        self.clock, self.max_attempts, self.deadline_s, self.started, self.attempts = clock, max_attempts, deadline_s, clock(), 0


def _cancel_codes(err):
    return [c for c in (r.get("Code", "None") for r in (err.body or {}).get("CancellationReasons", [])) if c != "None"]


def is_retryable(err):
    """True only for a code on the closed RETRYABLE list; a cancelled transaction only when it names at least one reason and every named reason is a conflict or a throttle."""
    if err.code in NEVER_RETRY:
        return False
    if err.code == "TransactionCanceledException":
        codes = _cancel_codes(err)
        return bool(codes) and all(c in CONFLICT_REASONS for c in codes)
    return err.code in RETRYABLE


def request_not_applied(err):
    """The error proves the request was rejected before it changed anything."""
    return err.code in NOT_APPLIED or (err.code == "TransactionCanceledException" and is_retryable(err))


def write_is_retry_safe(op, payload, err, idempotent=False):
    if op not in WRITE_OPS or request_not_applied(err):
        return True
    return idempotent or "ClientRequestToken" in payload


def transport_retry_safe(op, payload, idempotent=False):
    """A transport error says nothing about whether the request landed: a read may repeat it, a write only when repeating cannot apply it twice."""
    return op not in WRITE_OPS or idempotent or "ClientRequestToken" in payload


def _pause(budget, sleep, rng):
    """False when the next retry would pass the deadline; else sleeps one full-jitter delay and returns True."""
    delay = rng() * min(MAX_DELAY_S, BASE_DELAY_S * 2 ** (budget.attempts - 1))
    if budget.clock() - budget.started + delay > budget.deadline_s:
        return False
    sleep(delay)
    return True


def call_with_retry(op, payload, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                    idempotent=False, max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S, budget=None):
    send = send or ddb.call
    budget = budget or Budget(clock, max_attempts, deadline_s)
    while True:
        budget.attempts += 1
        left = budget.deadline_s - (budget.clock() - budget.started)
        try:
            return send(op, payload, endpoint, timeout=max(DEADLINE_OVERSHOOT_S, min(ATTEMPT_TIMEOUT_S, left)))
        except DdbError as e:
            if not is_retryable(e) or not write_is_retry_safe(op, payload, e, idempotent):
                raise
            last, ambiguous = e, not request_not_applied(e)
        except TRANSPORT_ERRORS as e:
            if not transport_retry_safe(op, payload, idempotent):
                raise
            last, ambiguous = e, True
        if budget.attempts >= budget.max_attempts or not _pause(budget, sleep, rng):
            raise BudgetExhausted(op, last, budget.attempts, budget.clock() - budget.started, ambiguous) from last


def batch_write_all(request_items, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                    max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S):
    """BatchWriteItem of PutRequest / DeleteRequest entries (idempotent by key: declared so), at most 25 per call (the caller chunks)."""
    pending, budget, rounds = request_items, Budget(clock, max_attempts, deadline_s), 0
    while True:
        rounds += 1
        out = call_with_retry("BatchWriteItem", {"RequestItems": pending}, endpoint=endpoint, send=send, sleep=sleep, rng=rng, idempotent=True, budget=budget)
        pending = {t: v for t, v in (out.get("UnprocessedItems") or {}).items() if v}
        if not pending:
            return rounds
        if budget.attempts >= budget.max_attempts or not _pause(budget, sleep, rng):
            raise UnprocessedRemaining(pending, rounds)


def batch_get_all(request_items, *, endpoint=None, send=None, sleep=time.sleep, clock=time.monotonic, rng=random.random,
                  max_attempts=MAX_ATTEMPTS, deadline_s=TOTAL_DEADLINE_S):
    """BatchGetItem; returns {table: [items]} merged over every round, re-driving UnprocessedKeys."""
    pending, budget, rounds, got = request_items, Budget(clock, max_attempts, deadline_s), 0, {}
    while True:
        rounds += 1
        out = call_with_retry("BatchGetItem", {"RequestItems": pending}, endpoint=endpoint, send=send, sleep=sleep, rng=rng, budget=budget)
        for t, items in (out.get("Responses") or {}).items():
            got.setdefault(t, []).extend(items)
        pending = {t: v for t, v in (out.get("UnprocessedKeys") or {}).items() if v.get("Keys")}
        if not pending:
            return got
        if budget.attempts >= budget.max_attempts or not _pause(budget, sleep, rng):
            raise UnprocessedRemaining(pending, rounds)
