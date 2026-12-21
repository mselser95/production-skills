"""Applies webhook events delivered at least once by the sender."""
import threading


class Receiver:
    def __init__(self, apply):
        self._apply = apply
        self._lock = threading.Lock()
        self._done = set()
        self._inflight = {}

    def handle(self, event):
        eid = event.get("id") if isinstance(event, dict) else None
        if not isinstance(eid, str):
            raise ValueError("event needs a string id")
        while True:
            with self._lock:
                if eid in self._done:
                    return "duplicate"
                gate = self._inflight.get(eid)
                mine = gate is None
                if mine:
                    gate = self._inflight[eid] = threading.Event()
            if mine:
                break
            gate.wait()
        try:
            self._apply(event)
        except BaseException:
            with self._lock:
                del self._inflight[eid]
            gate.set()
            raise
        with self._lock:
            self._done.add(eid)
            del self._inflight[eid]
        gate.set()
        return "applied"
