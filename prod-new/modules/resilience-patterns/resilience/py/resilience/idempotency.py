import threading

from .errors import KeyInUse, KeyReuse


def new_key(rand16):
    """The key for ONE logical operation. rand16() returns 16 random bytes (secrets.token_bytes in production, a fixed source in tests)."""
    return bytes(rand16()).hex()


class IdempotencyStore:
    """The SERVER half: the first request with a key runs, a duplicate returns the stored outcome without running again, the same key
    with a different fingerprint is refused, a duplicate while the first runs is refused, entries expire after ttl."""

    def __init__(self, clock, ttl):
        self.clock, self.ttl = clock, ttl
        self._lock, self._m = threading.Lock(), {}

    def do(self, key, fingerprint, fn):
        with self._lock:
            e = self._m.get(key)
            if e is not None and e["expires"] <= self.clock.now():
                del self._m[key]
                e = None
            if e is not None:
                if e["fp"] != fingerprint:
                    raise KeyReuse()
                if not e["done"]:
                    raise KeyInUse()
                if e["err"] is not None:
                    raise e["err"]
                return e["val"]
            e = {"fp": fingerprint, "done": False, "val": None, "err": None, "expires": self.clock.now() + self.ttl}
            self._m[key] = e
        try:
            v = fn()
        except Exception as err:
            with self._lock:
                e["err"], e["done"] = err, True
            raise
        with self._lock:
            e["val"], e["done"] = v, True
        return v
