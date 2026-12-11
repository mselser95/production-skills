"""Input validation. Pure: no I/O, no clock."""

_DIGITS = frozenset("0123456789")


def parse_qty(s):
    t = s.strip()
    if not t or any(c not in _DIGITS for c in t):
        raise ValueError("not a quantity: %r" % (s,))
    n = int(t)
    if not 1 <= n <= 999:
        raise ValueError("quantity out of range 1..999: %r" % (s,))
    return n
