"""Pricing helpers. Money is integer cents."""


def line_total(unit_cents, qty):
    return unit_cents * qty


def round_div(n, d):
    """n / d rounded half up, integers only."""
    return (2 * n + d) // (2 * d)


def tax_cents(amount_cents, bps):
    return round_div(amount_cents * bps, 10000)
