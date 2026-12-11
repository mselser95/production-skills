"""Net price after a percentage discount."""


def net_price(list_cents, discount_pct):
    if not 0 <= discount_pct <= 100:
        raise ValueError("discount_pct out of range")
    return round(list_cents * (100 - discount_pct) / 100)
