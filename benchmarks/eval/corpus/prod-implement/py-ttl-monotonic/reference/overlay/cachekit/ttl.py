"""A small in-process TTL cache. The clock is injected so tests can drive it."""
import math
import time


class TTLCache:
    def __init__(self, ttl_s, clock=None):
        if isinstance(ttl_s, bool) or not isinstance(ttl_s, (int, float)) or not math.isfinite(ttl_s) or ttl_s <= 0:
            raise ValueError("ttl_s must be a finite number > 0")
        self._ttl = ttl_s
        self._clock = clock or time          # anything with .time() and .monotonic()
        self._data = {}                      # key -> (value, monotonic reading when set)

    def _live(self, key):
        hit = self._data.get(key)
        if hit is None:
            return None
        elapsed = self._clock.monotonic() - hit[1]
        if elapsed >= self._ttl:
            del self._data[key]
            return None
        return hit[0], self._ttl - elapsed

    def set(self, key, value):
        self._data[key] = (value, self._clock.monotonic())

    def get(self, key, default=None):
        live = self._live(key)
        return default if live is None else live[0]

    def expires_in(self, key):
        live = self._live(key)
        return None if live is None else float(live[1])

    def expires_at(self, key):
        left = self.expires_in(key)
        return None if left is None else self._clock.time() + left

    def __len__(self):
        for key in list(self._data):
            self._live(key)
        return len(self._data)
