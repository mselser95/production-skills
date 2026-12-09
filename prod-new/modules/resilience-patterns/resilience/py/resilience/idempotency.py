import heapq
import itertools
import threading

from .errors import KeyInUse, KeyReuse, StoreFull


def new_key(rand16):
    """The key for ONE logical operation. rand16() returns 16 random bytes (secrets.token_bytes in production, a fixed source in tests)."""
    return bytes(rand16()).hex()


class IdempotencyStore:
    """The SERVER half: the first request with a key runs, a duplicate returns the stored outcome without running again, the same key
    with a different fingerprint is refused, a duplicate while the first runs is refused, entries expire `ttl` after they complete.
    Safe for concurrent use.

    Memory is bounded two ways. Expired entries are evicted on every call, in expiry order (a min-heap), so a stream of distinct keys does
    not grow the map past the live set. `max_entries` (0 = unbounded, not for production) caps the live set: at the cap a NEW key is
    refused with StoreFull rather than evicting a live one, because evicting a live key re-opens a duplicate write. Size it as rate x ttl
    with headroom.

    This in-memory store is a reference for the rules. A real store must persist the key and the effect in ONE transaction, or a crash
    between them re-creates the duplicate this exists to prevent."""

    def __init__(self, clock, ttl, max_entries=0):
        self.clock, self.ttl, self.max_entries = clock, ttl, max_entries
        self._lock, self._m, self._heap, self._seq = threading.Lock(), {}, [], itertools.count()

    def __len__(self):
        with self._lock:
            return len(self._m)

    def _prune(self, now):
        """Evict every completed entry whose expiry has passed. Callers hold the lock."""
        while self._heap and self._heap[0][0] <= now:
            _, _, key, e = heapq.heappop(self._heap)
            if self._m.get(key) is e and e["done"]:
                del self._m[key]

    def do(self, key, fingerprint, fn):
        seen = None
        with self._lock:
            self._prune(self.clock.now())
            e = self._m.get(key)
            if e is not None:
                seen = (e["fp"], e["done"], e["val"], e["err"])  # read under the lock: the first request writes them under it
            elif self.max_entries > 0 and len(self._m) >= self.max_entries:
                raise StoreFull()
            else:
                e = {"fp": fingerprint, "done": False, "val": None, "err": None}
                self._m[key] = e  # in flight: no expiry yet, so it cannot be evicted while it runs
        if seen is not None:
            fp, done, val, err = seen
            if fp != fingerprint:
                raise KeyReuse()
            if not done:
                raise KeyInUse()
            if err is not None:
                raise err
            return val
        try:
            v = fn()
        except Exception as err:
            self._complete(key, e, None, err)
            raise
        self._complete(key, e, v, None)
        return v

    def _complete(self, key, e, val, err):
        with self._lock:
            e["val"], e["err"], e["done"] = val, err, True
            heapq.heappush(self._heap, (self.clock.now() + self.ttl, next(self._seq), key, e))
