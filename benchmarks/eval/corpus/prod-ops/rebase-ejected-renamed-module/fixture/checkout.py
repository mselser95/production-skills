"""Checkout labels and totals."""
from util.money import fmt


def label(c):
    return "$" + fmt(c)


def subtotal(lines):
    return sum(lines)


def with_tax(c):
    return c + (c * 8 + 50) // 100


def receipt(lines):
    return "\n".join(label(c) for c in lines)
