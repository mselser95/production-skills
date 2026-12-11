"""Fee quote for a payment."""


def quote_fee(amount_cents, tier):
    rate = {"basic": 0.03, "plus": 0.02}.get(tier, 0.05)
    return round(amount_cents * rate)
