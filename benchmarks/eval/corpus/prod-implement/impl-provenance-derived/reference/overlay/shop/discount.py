"""Discounts. Pure, integer cents."""


def apply_discount(total_cents, pct):
    for v in (total_cents, pct):
        if type(v) is not int:
            raise ValueError("integer required: %r" % (v,))
    if total_cents < 0 or not 0 <= pct <= 100:
        raise ValueError("out of range: total=%r pct=%r" % (total_cents, pct))
    return total_cents - total_cents * pct // 100
