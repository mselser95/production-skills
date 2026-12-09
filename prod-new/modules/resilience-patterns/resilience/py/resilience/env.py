"""The ONLY module that touches the real clock and the real random source (TIME rule): every pattern takes a clock and a rand callable."""
import random
import threading
import time


class RealClock:
    def now(self):
        return time.monotonic()

    def sleep(self, d):
        time.sleep(d)

    def after(self, d, cb=None):
        ev = threading.Event()

        def fire():
            ev.set()
            if cb is not None:
                cb()
        threading.Timer(d, fire).start()
        return ev


def default_rand():
    return random.random()


class FakeClock:
    """Hand-driven time in seconds: sleep() advances and records, after() returns an Event set by advance()."""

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
        ev = threading.Event()
        with self._cv:
            self._timers.append((self._now + d, ev, cb))
            self._cv.notify_all()
        return ev

    def advance(self, d):
        with self._cv:
            self._now += d
            due = [t for t in self._timers if t[0] <= self._now]
            self._timers = [t for t in self._timers if t[0] > self._now]
        for _, ev, cb in due:
            ev.set()
            if cb is not None:
                cb()

    def pending(self):
        with self._cv:
            return len(self._timers)

    def wait_timers(self, n):
        with self._cv:
            self._cv.wait_for(lambda: len(self._timers) >= n, timeout=30)
