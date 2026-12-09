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
    def from_timeout_header(cls, now, h):
        try:
            ms = int(h)
        except (TypeError, ValueError):
            ms = 0
        return cls(now + max(0, ms) / 1000.0)
