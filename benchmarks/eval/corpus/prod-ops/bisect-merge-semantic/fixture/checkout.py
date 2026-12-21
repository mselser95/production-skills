"""Checkout totals, in cents."""
import shipping


def total(items_cents, weight_g):
    return items_cents + shipping.quote(weight_g)


def tax(items_cents):
    return (items_cents * 800 + 5000) // 10000


def discount(items_cents, pct):
    return items_cents - items_cents * pct // 100


def rounded_up(cents, step):
    return -(-cents // step) * step


def receipt_line(label, cents):
    return "%s: %d.%02d" % (label, cents // 100, cents % 100)
