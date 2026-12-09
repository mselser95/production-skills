import threading

from . import metrics
from .errors import CircuitOpen

CLOSED, HALF_OPEN, OPEN = 0, 1, 2


class Breaker:
    """Opens after `threshold` consecutive failures, refuses fast for `cooldown`, then admits ONE probe (half-open): success closes it,
    failure re-opens it for another full cooldown."""

    def __init__(self, clock, threshold, cooldown, obs=None, dependency=""):
        self.clock, self.threshold, self.cooldown, self.obs, self.dependency = clock, threshold, cooldown, obs, dependency
        self._lock = threading.Lock()
        self.state, self._fails, self._opened_at, self._probing = CLOSED, 0, 0.0, False

    def _set(self, s):
        self.state = s
        if self.obs is not None:
            self.obs.set(metrics.BREAKER_STATE, self.dependency, s)

    def allow(self):
        with self._lock:
            if self.state == OPEN:
                if self.clock.now() - self._opened_at < self.cooldown:
                    return False
                self._set(HALF_OPEN)
                self._probing = True
                return True
            if self.state == HALF_OPEN:
                if self._probing:
                    return False
                self._probing = True
                return True
            return True

    def record(self, success):
        with self._lock:
            if success:
                self._fails, self._probing = 0, False
                if self.state != CLOSED:
                    self._set(CLOSED)
                return
            self._fails += 1
            if self.state == HALF_OPEN or (self.state == CLOSED and self._fails >= self.threshold):
                self._probing = False
                self._opened_at = self.clock.now()
                self._set(OPEN)
                metrics.inc(self.obs, metrics.BREAKER_OPENED, self.dependency)


def breaker_call(b, dl, call, counts=None):
    """counts(err) -> True when the error should trip the breaker; None counts every error."""
    if not b.allow():
        metrics.inc(b.obs, metrics.BREAKER_REJECTED, b.dependency)
        raise CircuitOpen()
    try:
        v = call(dl)  # resilience:outbound deadline=dl
    except Exception as err:
        b.record(counts is not None and not counts(err))
        raise
    b.record(True)
    return v
