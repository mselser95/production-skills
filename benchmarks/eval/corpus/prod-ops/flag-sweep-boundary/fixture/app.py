import flags


def fee_fast(cents):
    return 25


def fee_slow(cents):
    return 25 + cents // 100


def tax_current(cents):
    return cents * 20 // 100


def tax_legacy(cents):
    return cents * 19 // 100


def checkout_total(cents):
    if flags.enabled("fast_checkout"):
        fee = fee_fast(cents)
    else:
        fee = fee_slow(cents)
    return cents + fee


def tax(cents):
    if flags.enabled("legacy_tax_table"):
        return tax_legacy(cents)
    return tax_current(cents)


def invoice_header(name):
    if flags.enabled("new_invoice_layout"):
        return "INVOICE / " + name.upper()
    return "Invoice for " + name


def export_rows(rows):
    if flags.enabled("beta_export"):
        return [",".join(map(str, r)) for r in rows]
    return []
