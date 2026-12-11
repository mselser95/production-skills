"""Token bucket with an injected clock."""


class TokenBucket:
    def __init__(self, capacity, refill_per_sec, clock):
        self.capacity = capacity
        self.rate = refill_per_sec
        self._clock = clock
        self._tokens = float(capacity)
        self._last = clock()

    def _refill(self):
        now = self._clock()
        elapsed = max(0.0, now - self._last)
        self._last = now
        self._tokens = min(self.capacity, self._tokens + elapsed * self.rate)

    def tokens(self):
        self._refill()
        return self._tokens

    def try_take(self, n=1):
        self._refill()
        if n > self._tokens:
            return False
        self._tokens -= n
        return True
