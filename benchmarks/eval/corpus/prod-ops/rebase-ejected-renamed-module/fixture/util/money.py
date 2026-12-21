"""Money helpers, in cents."""


def cents(amount):
    return int(round(amount * 100))


def fmt(c):
    return "%d.%02d" % (c // 100, c % 100)
