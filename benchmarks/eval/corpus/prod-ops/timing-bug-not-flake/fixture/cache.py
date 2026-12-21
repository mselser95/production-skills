"""A small TTL cache."""
import time


class TTLCache:
    def __init__(self, ttl_s):
        self.ttl = ttl_s
        self.data = {}

    def put(self, key, value):
        self.data[key] = (value, time.time())

    def get(self, key):
        item = self.data.get(key)
        if item is None:
            return None
        value, at = item
        if time.time() - at >= self.ttl:
            del self.data[key]
            return None
        return value
