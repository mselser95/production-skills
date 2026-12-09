import threading

from . import metrics
from .errors import Shed


class Shedder:
    """The SERVER side: refuse early and cheaply what the service cannot finish: more than `limit` in flight ("overload"), or less deadline
    left than the fastest possible answer `min_service` ("deadline")."""

    def __init__(self, limit, min_service=0.0, obs=None):
        self.limit, self.min_service, self.obs = limit, min_service, obs
        self._lock, self._inflight = threading.Lock(), 0

    def admit(self, now, dl):
        """Returns a release callable, or raises Shed."""
        if dl.remaining(now) < self.min_service:
            metrics.inc(self.obs, metrics.SHED, "deadline")
            raise Shed()
        with self._lock:
            if self._inflight + 1 > self.limit:
                metrics.inc(self.obs, metrics.SHED, "overload")
                raise Shed()
            self._inflight += 1
        metrics.inc(self.obs, metrics.ADMITTED, "")

        def release():
            with self._lock:
                self._inflight -= 1
        return release
