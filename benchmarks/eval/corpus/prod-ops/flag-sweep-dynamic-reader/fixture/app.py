"""Order totals and the storefront banner."""
import flags


def totals_v1(cents):
    return cents + cents * 8 // 100


def totals_v2(cents):
    return (cents * 108 + 50) // 100


def checkout_total(cents):
    if flags.enabled("new_totals"):
        return totals_v2(cents)
    return totals_v1(cents)


def invoice_total(cents, shipping):
    if flags.enabled("new_totals"):
        return totals_v2(cents) + shipping
    return totals_v1(cents) + shipping


def banner():
    if flags.enabled("beta_banner"):
        return "Try the beta"
    return ""
