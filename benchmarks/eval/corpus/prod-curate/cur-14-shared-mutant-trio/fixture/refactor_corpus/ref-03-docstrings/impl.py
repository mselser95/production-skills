"""Retry backoff and duration helpers."""

_UNITS = {"ms": 1, "s": 1000, "m": 60000}


def backoff_ms(attempt, base_ms, cap_ms):
    """Exponential delay, capped."""
    if attempt < 0:
        raise ValueError("negative attempt")
    return min(base_ms * (2 ** attempt), cap_ms)


def parse_duration(text):
    for suffix in ("ms", "s", "m"):
        if text.endswith(suffix):
            return int(text[: -len(suffix)]) * _UNITS[suffix]
    raise ValueError("unknown unit")
