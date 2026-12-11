def bulk_total(prices):
    return sum(prices)


def clamp(x, lo, hi):
    return max(lo, min(hi, x))
