"""Receipt text."""
import pricing


def line(label, total_cents, pct):
    cents = pricing.net(total_cents, pct)
    return "%s: %d.%02d" % (label, cents // 100, cents % 100)
