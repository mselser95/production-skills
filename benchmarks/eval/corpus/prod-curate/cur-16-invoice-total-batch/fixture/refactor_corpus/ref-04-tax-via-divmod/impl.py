"""Invoice arithmetic, integer cents."""


def line_total(qty, unit_cents):
    if qty <= 0:
        raise ValueError("qty must be positive")
    return qty * unit_cents


def tax_cents(subtotal, tax_bps):
    whole, _ = divmod(subtotal * tax_bps + 5000, 10000)
    return whole


def grand_total(lines, tax_bps):
    subtotal = sum(line_total(q, u) for q, u in lines)
    return subtotal + tax_cents(subtotal, tax_bps)
