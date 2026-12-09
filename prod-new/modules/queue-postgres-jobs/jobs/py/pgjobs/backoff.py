"""Retry delay: exponential, capped, with jitter. Pure integer arithmetic (milliseconds, parts per million), so the Python and Go
versions return the same number for the same input and the property tests can pin exact values.

The delay for the n-th failed attempt lies in [ceiling(n) / 2, ceiling(n)) where ceiling(n) = min(cap, base * 2^(n-1)).
Half-jitter: the lower bound keeps a retry storm from collapsing to zero, the spread keeps many failures from retrying together."""
BASE_MS = 5_000
CAP_MS = 3_600_000
PPM = 1_000_000


def ceiling_ms(attempt, base_ms=BASE_MS, cap_ms=CAP_MS):
    if attempt < 1:
        raise ValueError("attempt starts at 1")
    if base_ms < 2 or cap_ms < base_ms:
        raise ValueError("need 2 <= base <= cap")
    d = base_ms
    for _ in range(attempt - 1):
        if d >= cap_ms // 2 + 1:      # doubling would reach or pass the cap
            return cap_ms
        d *= 2
    return d


def delay_ms(attempt, r_ppm, base_ms=BASE_MS, cap_ms=CAP_MS):
    """r_ppm is a random integer in [0, 1_000_000), drawn by the caller (random.randrange(PPM))."""
    if not 0 <= r_ppm < PPM:
        raise ValueError("r_ppm outside [0, 1_000_000)")
    c = ceiling_ms(attempt, base_ms, cap_ms)
    half = c // 2
    return half + (c - half) * r_ppm // PPM
