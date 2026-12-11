"""Fee and split helpers."""


def _scaled(amount, bps):
    return amount * bps


def fee_cents(amount, bps, min_cents=0):
    """Fee in cents, half up, never below min_cents."""
    if amount < 0:
        raise ValueError("negative amount")
    raw = (_scaled(amount, bps) + 5000) // 10000
    return max(raw, min_cents)


def split_cents(total, n):
    """Split total into n parts; the remainder goes to the first parts."""
    base, rem = divmod(total, n)
    return [base + (1 if i < rem else 0) for i in range(n)]
