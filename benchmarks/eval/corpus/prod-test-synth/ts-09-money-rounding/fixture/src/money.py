"""Money rounding and allocation, integer cents."""
from decimal import Decimal, ROUND_HALF_EVEN, InvalidOperation


def to_cents(s):
    try:
        d = Decimal(s)
    except (InvalidOperation, TypeError):
        raise ValueError("bad amount")
    if not d.is_finite():
        raise ValueError("bad amount")
    return int((d * 100).quantize(Decimal(1), rounding=ROUND_HALF_EVEN))


def allocate(total, weights):
    if total < 0 or not weights or any(w < 0 for w in weights) or sum(weights) == 0:
        raise ValueError("bad allocation")
    s = sum(weights)
    base = [total * w // s for w in weights]
    rem = [total * w % s for w in weights]
    left = total - sum(base)
    order = sorted(range(len(weights)), key=lambda i: (-rem[i], i))
    for i in order[:left]:
        base[i] += 1
    return base
