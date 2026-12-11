"""Retry backoff and duration helpers."""


def backoff_ms(attempt, base_ms, cap_ms):
    if attempt < 0:
        raise ValueError("negative attempt")
    return min(base_ms * (2 ** attempt), cap_ms)


def parse_duration(text):
    if text.endswith("ms"):
        return int(text[:-2])
    if text.endswith("s"):
        return int(text[:-1]) * 1000
    if text.endswith("m"):
        return int(text[:-1]) * 60000
    raise ValueError("unknown unit")
