"""A small in-process TTL cache. The clock is injected so tests can drive it."""
import time


class TTLCache:
    def __init__(self, ttl_s, clock=None):
        self._ttl = ttl_s
        self._clock = clock or time          # anything with .time() and .monotonic()
        self._data = {}                      # key -> (value, monotonic reading when set)

    def set(self, key, value):
        self._data[key] = (value, self._clock.monotonic() + self._ttl)

    def get(self, key, default=None):
        hit = self._data.get(key)
        if hit is None:
            return default
        value, expires_at = hit
        if self._clock.monotonic() > expires_at:
            del self._data[key]
            return default
        return value

    def expires_in(self, key):
        hit = self._data.get(key)
        return None if hit is None else hit[1] - self._clock.monotonic()

    def expires_at(self, key):
        left = self.expires_in(key)
        return None if left is None else self._clock.time() + left

    def __len__(self):
        return len(self._data)
