"""Fee and split helpers."""


def _scaled(amount, bps):
    return amount * bps


def fee_cents(amount, bps, min_cents=0):
    raw = (_scaled(amount, bps) + 5000) // 10000
    if amount < 0:
        raise ValueError("negative amount")
    return max(raw, min_cents)


def split_cents(total, n):
    base, rem = divmod(total, n)
    return [base + (1 if i < rem else 0) for i in range(n)]
