"""Token bucket helpers."""


def _clamp(value, cap):
    return value if value < cap else cap


def refill(tokens, elapsed_s, rate, cap):
    if elapsed_s < 0:
        raise ValueError("negative elapsed")
    grown = tokens + elapsed_s * rate
    return _clamp(grown, cap)


def take(tokens, cost):
    if cost <= 0:
        raise ValueError("cost must be positive")
    if tokens >= cost:
        return True, tokens - cost
    return False, tokens
