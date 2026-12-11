def line_total(qty, unit_cents):
    return qty * unit_cents


def apply_discount(total_cents, pct):
    return total_cents - total_cents * pct // 100


def tax(total_cents, bps):
    return (total_cents * bps + 5000) // 10000
