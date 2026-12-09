import heapq
import itertools
import threading

from .errors import Abandoned, KeyInUse, KeyReuse, StoreFull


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

    A first request that raises ANYTHING, BaseException included (KeyboardInterrupt, SystemExit), is finished in a finally: the key is
    recorded as failed (Abandoned for a BaseException that is not an Exception; the exception itself otherwise), not deleted, because its
    effect may have happened and deleting would let a retry run the write twice. It expires `ttl` later and the exception propagates. A
    first request that hangs is recorded as Abandoned once `max_in_flight` passes. Either way a key cannot stay in flight forever.

    This in-memory store is a reference for the rules. A real store must persist the key and the effect in ONE transaction, or a crash
    between them re-creates the duplicate this exists to prevent."""

    def __init__(self, clock, ttl, max_entries=0, max_in_flight=0):
        self.clock, self.ttl, self.max_entries = clock, ttl, max_entries
        self.max_in_flight = max_in_flight or ttl  # a first request running longer than this is recorded as Abandoned
        self._lock, self._m, self._heap, self._seq = threading.Lock(), {}, [], itertools.count()

    def __len__(self):
        with self._lock:
            return len(self._m)

    def _prune(self, now):
        """Act on every heap item whose time has passed: evict a completed entry, record an entry still in flight past its limit as
        Abandoned. Items that no longer match the entry's current expiry are stale. Callers hold the lock."""
        while self._heap and self._heap[0][0] <= now:
            at, _, key, e = heapq.heappop(self._heap)
            if self._m.get(key) is not e or e["expires"] != at:
                continue
            if e["done"]:
                del self._m[key]
            else:
                self._finish(key, e, None, Abandoned())

    def _finish(self, key, e, val, err):
        """Record the outcome and (re)start the entry's TTL. Callers hold the lock."""
        e["val"], e["err"], e["done"] = val, err, True
        e["expires"] = self.clock.now() + self.ttl
        heapq.heappush(self._heap, (e["expires"], next(self._seq), key, e))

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
                e = {"fp": fingerprint, "done": False, "val": None, "err": None, "expires": self.clock.now() + self.max_in_flight}
                self._m[key] = e  # in flight until fn returns, raises, or max_in_flight passes
                heapq.heappush(self._heap, (e["expires"], next(self._seq), key, e))
        if seen is not None:
            fp, done, val, err = seen
            if fp != fingerprint:
                raise KeyReuse()
            if not done:
                raise KeyInUse()
            if err is not None:
                raise err
            return val
        finished = False
        try:
            v = fn()
            finished = True
        except Exception as err:
            finished = True
            with self._lock:
                self._finish(key, e, None, err)
            raise
        finally:
            if not finished:  # a BaseException (KeyboardInterrupt, SystemExit, ...): record it, the exception keeps propagating
                with self._lock:
                    self._finish(key, e, None, Abandoned())
        with self._lock:
            self._finish(key, e, v, None)
        return v
