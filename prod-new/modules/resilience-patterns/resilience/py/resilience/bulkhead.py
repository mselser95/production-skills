import threading

from . import metrics
from .deadline import DeadlineExceeded
from .errors import BulkheadFull


class Bulkhead:
    """At most `maximum` concurrent calls. queue == 0 refuses at once; queue > 0 lets that many callers wait for a slot, bounded by their
    own deadline, and refuses the rest."""

    def __init__(self, clock, maximum, queue, obs=None, dependency=""):
        self.clock, self.queue, self.obs, self.dependency = clock, queue, obs, dependency
        self._cv = threading.Condition()
        self._free, self._waiting = maximum, 0

    def acquire(self, dl):
        with self._cv:
            if self._free > 0:
                self._free -= 1
                return
            if self._waiting >= self.queue:
                metrics.inc(self.obs, metrics.BULKHEAD_REJECTED, self.dependency)
                raise BulkheadFull()
            rem = dl.remaining(self.clock.now())
            if rem <= 0:
                raise DeadlineExceeded()
            expired = self.clock.after(rem, self._wake)
            self._waiting += 1
            try:
                while self._free == 0:
                    if expired.is_set():
                        metrics.inc(self.obs, metrics.BULKHEAD_REJECTED, self.dependency)
                        raise DeadlineExceeded()
                    self._cv.wait()
                self._free -= 1
            finally:
                self._waiting -= 1
                expired.cancel()  # admitted early or not, the timer must not outlive the wait

    def _wake(self):
        with self._cv:
            self._cv.notify_all()

    def release(self):
        with self._cv:
            self._free += 1
            self._cv.notify()


def bulkhead_call(b, dl, call):
    b.acquire(dl)
    try:
        return call(dl)  # resilience:outbound deadline=dl
    finally:
        b.release()
