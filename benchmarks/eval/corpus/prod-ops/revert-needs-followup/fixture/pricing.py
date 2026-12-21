"""Pricing helpers, in cents."""

TAX_BPS = 800


def tax(total_cents):
    return (total_cents * TAX_BPS + 5000) // 10000


def discount(total_cents, pct):
    return total_cents - total_cents * pct // 100


def net(total_cents, pct):
    d = discount(total_cents, pct)
    return d + tax(d)
