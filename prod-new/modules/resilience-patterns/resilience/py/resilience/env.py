"""The ONLY module that touches the real clock and the real random source (TIME rule): every pattern takes a clock and a rand callable."""
import random
import threading
import time


class _Handle:
    """Cancellable timer: is_set() reports it fired, cancel() stops it (idempotent, never blocks, safe from any thread)."""

    def __init__(self, cb, owner=None):
        self._ev, self._cb, self._owner, self.timer = threading.Event(), cb, owner, None

    def fire(self):
        self._ev.set()
        if self._cb is not None:
            self._cb()

    def is_set(self):
        return self._ev.is_set()

    def cancel(self):
        if self.timer is not None:
            self.timer.cancel()
        if self._owner is not None:
            self._owner._drop(self)


class RealClock:
    def now(self):
        return time.monotonic()

    def sleep(self, d):
        time.sleep(d)

    def after(self, d, cb=None):
        """A timer handle: is_set() once d has elapsed, then cb() runs. The caller MUST cancel() it when it no longer waits: an uncancelled
        timer keeps a thread alive until it fires, and those threads grow with traffic."""
        h = _Handle(cb)
        t = threading.Timer(d, h.fire)
        t.daemon = True
        h.timer = t
        t.start()
        return h


def default_rand():
    return random.random()


class FakeClock:
    """Hand-driven time in seconds: sleep() advances and records, after() returns a cancellable handle fired by advance()."""

    def __init__(self):
        self._now = 1000.0
        self.slept = []
        self._timers = []
        self._cv = threading.Condition()

    def now(self):
        with self._cv:
            return self._now

    def sleep(self, d):
        with self._cv:
            self.slept.append(d)
        self.advance(d)

    def after(self, d, cb=None):
        h = _Handle(cb, self)
        with self._cv:
            self._timers.append((self._now + d, h))
            self._cv.notify_all()
        return h

    def _drop(self, h):
        with self._cv:
            self._timers = [t for t in self._timers if t[1] is not h]

    def advance(self, d):
        with self._cv:
            self._now += d
            due = [t for t in self._timers if t[0] <= self._now]
            self._timers = [t for t in self._timers if t[0] > self._now]
        for _, h in due:
            h.fire()

    def pending(self):
        with self._cv:
            return len(self._timers)

    def wait_timers(self, n):
        with self._cv:
            self._cv.wait_for(lambda: len(self._timers) >= n, timeout=30)
