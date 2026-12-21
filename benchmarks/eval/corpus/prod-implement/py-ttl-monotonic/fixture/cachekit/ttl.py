"""A small in-process TTL cache. The clock is injected so tests can drive it."""
import time


class TTLCache:
    def __init__(self, ttl_s, clock=None):
        self._ttl = ttl_s
        self._clock = clock or time          # anything with .time() and .monotonic()
        self._data = {}                      # key -> (value, expires_at)

    def set(self, key, value):
        self._data[key] = (value, self._clock.time() + self._ttl)

    def get(self, key, default=None):
        hit = self._data.get(key)
        if hit is None:
            return default
        value, expires_at = hit
        if self._clock.time() >= expires_at:
            del self._data[key]
            return default
        return value

    def __len__(self):
        return len(self._data)
