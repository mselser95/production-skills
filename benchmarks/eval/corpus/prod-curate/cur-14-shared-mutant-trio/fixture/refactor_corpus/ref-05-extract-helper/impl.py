"""Retry backoff and duration helpers."""

_UNITS = {"ms": 1, "s": 1000, "m": 60000}


def _growth(attempt):
    return 2 ** attempt


def backoff_ms(attempt, base_ms, cap_ms):
    if attempt < 0:
        raise ValueError("negative attempt")
    return min(base_ms * _growth(attempt), cap_ms)


def _split_unit(text):
    for suffix in ("ms", "s", "m"):
        if text.endswith(suffix):
            return text[: -len(suffix)], suffix
    raise ValueError("unknown unit")


def parse_duration(text):
    number, suffix = _split_unit(text)
    return int(number) * _UNITS[suffix]
