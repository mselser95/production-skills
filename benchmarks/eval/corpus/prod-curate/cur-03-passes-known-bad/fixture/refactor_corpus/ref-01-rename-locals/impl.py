"""Fee and split helpers."""


def _scaled(amount, bps):
    return amount * bps


def fee_cents(amount, bps, min_cents=0):
    if amount < 0:
        raise ValueError("negative amount")
    fee_raw = (_scaled(amount, bps) + 5000) // 10000
    return max(fee_raw, min_cents)


def split_cents(total, n):
    share, extra = divmod(total, n)
    return [share + (1 if i < extra else 0) for i in range(n)]
