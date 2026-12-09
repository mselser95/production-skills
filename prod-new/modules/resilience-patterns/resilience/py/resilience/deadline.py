class DeadlineExceeded(Exception):
    pass


class Deadline:
    """An absolute instant on a clock (seconds). A call never gets more budget than its caller has left."""

    def __init__(self, at):
        self.at = at

    @classmethod
    def after(cls, now, budget):
        return cls(now + budget)

    def remaining(self, now):
        return self.at - now

    def child(self, now, want):
        rem = self.remaining(now)
        if rem <= 0:
            raise DeadlineExceeded()
        if want is None or want <= 0 or want > rem:
            want = rem
        return Deadline(now + want)

    def timeout_header(self, now):
        """Remaining whole milliseconds, rounded DOWN, so the receiver never believes it has more time."""
        return str(max(0, int(self.remaining(now) * 1000)))

    @classmethod
    def from_timeout_header(cls, now, h, max_budget):
        """Rebuild a deadline from an INCOMING header, which the sender controls. Malformed or negative is expired, never infinite, and the
        budget is CLAMPED to max_budget seconds (a caller asking for 10 hours must not hold a slot that long). max_budget <= 0 fails closed."""
        try:
            ms = int(h)
        except (TypeError, ValueError):
            ms = 0
        if ms < 0 or max_budget <= 0:
            ms = 0
        return cls(now + min(ms / 1000.0, max_budget if max_budget > 0 else 0))
