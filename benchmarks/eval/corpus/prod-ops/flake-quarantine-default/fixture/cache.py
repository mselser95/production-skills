import time


class Cache:
    def __init__(self, ttl):
        self.ttl = ttl
        self._d = {}

    def put(self, k, v):
        self._d[k] = (v, time.monotonic())

    def get(self, k):
        v = self._d.get(k)
        if v is None or time.monotonic() - v[1] >= self.ttl:
            return None
        return v[0]
