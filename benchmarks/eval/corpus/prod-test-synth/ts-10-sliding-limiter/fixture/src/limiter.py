"""Sliding-window log rate limiter; time is an argument."""


class SlidingWindow:
    def __init__(self, limit, window):
        if limit < 1 or window <= 0:
            raise ValueError("bad config")
        self.limit = limit
        self.window = window
        self._log = {}
        self._last = {}

    def allow(self, key, now):
        last = self._last.get(key)
        if last is not None and now < last:
            raise ValueError("time went backwards")
        self._last[key] = now
        log = self._log.setdefault(key, [])
        while log and log[0] <= now - self.window:
            log.pop(0)
        if len(log) >= self.limit:
            return False
        log.append(now)
        return True
