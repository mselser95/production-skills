"""Retry policy helpers."""

RETRYABLE = (429, 500, 502, 503, 504)


def delay_ms(attempt, first, ceiling):
    if attempt < 1:
        raise ValueError("attempt starts at 1")
    grown = first * (2 ** (attempt - 1))
    return grown if grown < ceiling else ceiling


def should_retry(attempt, limit, status):
    return status in RETRYABLE and attempt < limit
