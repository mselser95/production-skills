"""Fee and split helpers."""


def _scaled(amount, bps):
    return amount * bps


def fee_cents(amount, bps, min_cents=0):
    if amount < 0:
        raise ValueError("negative amount")
    raw = (_scaled(amount, bps) + 5000) // 10000
    return max(raw, min_cents)


def split_cents(total, n):
    base, rem = divmod(total, n)
    return [base for i in range(n)]
