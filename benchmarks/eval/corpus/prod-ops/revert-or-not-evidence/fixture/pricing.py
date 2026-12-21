from decimal import Decimal


def discount(price, pct):
    return Decimal(price) * (Decimal(100) - Decimal(pct)) / Decimal(100)
