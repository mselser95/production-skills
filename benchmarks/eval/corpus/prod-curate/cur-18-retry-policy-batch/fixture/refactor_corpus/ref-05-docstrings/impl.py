"""Retry policy helpers."""

RETRYABLE = (429, 500, 502, 503, 504)


def delay_ms(attempt, base_ms, cap_ms):
    if attempt < 1:
        raise ValueError("attempt starts at 1")
    grown = base_ms * (2 ** (attempt - 1))
    return grown if grown < cap_ms else cap_ms


def should_retry(attempt, max_attempts, status):
    """Retry only transient statuses, within the attempt budget."""
    return status in RETRYABLE and attempt < max_attempts
