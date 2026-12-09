import threading
from dataclasses import dataclass, field
from typing import Callable, Optional

from . import metrics
from .deadline import Deadline, DeadlineExceeded
from .errors import BulkheadFull, CircuitOpen, RetryBudgetExhausted, Shed


@dataclass(frozen=True)
class Request:
    """The logical operation, not an attempt. A retry of a non-idempotent write is safe only with a key the server de-duplicates on."""
    idempotent: bool = False
    idempotency_key: str = ""


def may_retry(req):
    """The single gate every retry site consults."""
    return req.idempotent or req.idempotency_key != ""


class RetryBudget:
    """Each first attempt deposits `ratio` of a token, each retry withdraws one: retries are capped at a fraction of traffic."""

    def __init__(self, ratio, maximum):
        self.ratio, self.max, self.tokens = ratio, maximum, 0.0
        self._lock = threading.Lock()  # shared by every caller of a dependency: an unsynchronised check-then-decrement can overdraw

    def deposit(self):
        with self._lock:
            self.tokens = min(self.max, self.tokens + self.ratio)

    def withdraw(self):
        with self._lock:
            if self.tokens < 1:
                return False
            self.tokens -= 1
            return True


@dataclass
class RetryPolicy:
    max_attempts: int
    base: float
    cap: float
    per_try: float
    rand: Callable[[], float]
    budget: Optional[RetryBudget] = None
    retryable: Optional[Callable[[Exception], bool]] = None
    obs: object = None
    dependency: str = ""


def backoff(p, attempt, r):
    """Full jitter: uniform in [0, min(cap, base * 2**attempt)). r is the uniform draw in [0, 1)."""
    ceil = min(p.cap, p.base * (2 ** min(attempt, 62)))
    return r * ceil


def default_retryable(err):
    """Never retry the library's own refusals: retrying a shed or open-circuit answer is the amplification this module exists to stop."""
    return not isinstance(err, (CircuitOpen, BulkheadFull, Shed, DeadlineExceeded, RetryBudgetExhausted))


def retry(clock, p, req, dl, call):
    """`call` takes the attempt deadline, returns the value and raises on failure."""
    attempts = max(1, p.max_attempts)
    retryable = p.retryable or default_retryable
    if p.budget is not None:
        p.budget.deposit()
    metrics.inc(p.obs, metrics.CALLS, p.dependency)
    for attempt in range(attempts):
        child = dl.child(clock.now(), p.per_try)
        try:
            return call(child)  # resilience:outbound deadline=child
        except Exception as err:
            # resilience:retry-site
            if attempt + 1 >= attempts or not may_retry(req) or not retryable(err):
                raise
            if p.budget is not None and not p.budget.withdraw():
                metrics.inc(p.obs, metrics.RETRY_DENIED, p.dependency)
                raise RetryBudgetExhausted() from err
            wait = backoff(p, attempt, p.rand())
            if wait >= dl.remaining(clock.now()):
                raise  # sleeping past the deadline only delays the same failure
            metrics.inc(p.obs, metrics.RETRIES, p.dependency)
            clock.sleep(wait)
    raise DeadlineExceeded()
