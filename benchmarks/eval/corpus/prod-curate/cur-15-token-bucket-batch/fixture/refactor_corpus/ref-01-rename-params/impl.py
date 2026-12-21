"""Token bucket helpers."""


def _clamp(value, cap):
    return value if value < cap else cap


def refill(have, secs, rate, cap):
    if secs < 0:
        raise ValueError("negative elapsed")
    return _clamp(have + secs * rate, cap)


def take(have, need):
    if need <= 0:
        raise ValueError("need must be positive")
    if have >= need:
        return True, have - need
    return False, have
