"""Token bucket helpers."""


def _clamp(value, cap):
    return value if value < cap else cap


def refill(tokens, elapsed_s, rate, cap):
    if elapsed_s < 0:
        raise ValueError("negative elapsed")
    return _clamp(tokens + elapsed_s * rate, cap)


def take(tokens, cost):
    """Spend cost tokens or leave the bucket as it was."""
    if cost <= 0:
        raise ValueError("cost must be positive")
    if tokens >= cost:
        return True, tokens - cost
    return False, tokens
