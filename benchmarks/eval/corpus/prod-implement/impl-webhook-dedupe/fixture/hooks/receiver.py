"""Applies webhook events delivered at least once by the sender."""


class Receiver:
    def __init__(self, apply):
        self._apply = apply
        self._seen = set()

    def handle(self, event):
        eid = event.get("id")
        if eid in self._seen:
            return "duplicate"
        self._apply(event)
        self._seen.add(eid)
        return "applied"
