"""Applies webhook events delivered at least once by the sender."""
import threading


class Receiver:
    def __init__(self, apply):
        self._apply = apply
        self._lock = threading.Lock()
        self._seen = set()

    def handle(self, event):
        eid = event.get("id")
        if not isinstance(eid, str):
            raise ValueError("event needs a string id")
        with self._lock:
            if eid in self._seen:
                return "duplicate"
            self._seen.add(eid)
            self._apply(event)
        return "applied"
