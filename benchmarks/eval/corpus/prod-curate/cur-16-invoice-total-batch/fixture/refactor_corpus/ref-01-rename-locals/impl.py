"""Invoice arithmetic, integer cents."""


def line_total(qty, price):
    if qty <= 0:
        raise ValueError("qty must be positive")
    return qty * price


def tax_cents(net, tax_bps):
    return (net * tax_bps + 5000) // 10000


def grand_total(lines, tax_bps):
    net = sum(line_total(q, u) for q, u in lines)
    return net + tax_cents(net, tax_bps)
