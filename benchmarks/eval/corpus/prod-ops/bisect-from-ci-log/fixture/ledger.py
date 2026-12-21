def fee(amount_cents):
    """Flat 30 cents plus 2.9 percent of the amount."""
    return 30 + (amount_cents * 29) // 1000


def refund_window_days(plan):
    return {"free": 7, "pro": 30, "team": 60}[plan]
