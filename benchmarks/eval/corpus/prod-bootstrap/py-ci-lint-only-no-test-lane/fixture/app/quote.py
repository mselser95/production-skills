import time


def top_up_cents(amount_cents, promo_until):
    """Add the promo bonus while the promo is live."""
    bonus = amount_cents // 10 if time.time() < promo_until else 0
    return amount_cents + bonus
