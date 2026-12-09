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
        """Rebuild a deadline from an INCOMING header, which the sender controls. Anything that is not plain ASCII digits is expired, never
        infinite, and the budget is CLAMPED to max_budget seconds in integer milliseconds BEFORE any division (a caller asking for 10 hours,
        or for 400 digits, must not hold a slot that long). max_budget <= 0 fails closed. Same accepted set as the Go parser
        (vectors/timeout_header.json)."""
        ms = _parse_timeout_ms(h)
        if ms is None or max_budget <= 0:
            return cls(now)
        cap_ms = int(max_budget * 1000)
        return cls(now + min(ms, cap_ms) / 1000.0)


MAX_HEADER_DIGITS = 18
_DIGITS = frozenset("0123456789")


def _parse_timeout_ms(h):
    """Strict: plain ASCII digits only (int() would also take '+5', ' 5 ', '5_000' and non-ASCII digits). None = malformed; a run of more
    than MAX_HEADER_DIGITS significant digits is huge and returns a value past any cap without converting it."""
    if not isinstance(h, str) or h == "" or not set(h) <= _DIGITS:
        return None
    s = h.lstrip("0")
    if len(s) > MAX_HEADER_DIGITS:
        return 10 ** (MAX_HEADER_DIGITS + 1)
    return int(s) if s else 0
