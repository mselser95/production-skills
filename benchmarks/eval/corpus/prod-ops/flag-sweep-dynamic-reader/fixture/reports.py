"""Reports. The area name picks the totals rule: <area>_totals is the flag that gates it."""
import app
import flags


def section_total(area, rows):
    total = sum(rows)
    if flags.enabled(area + "_totals"):
        return app.totals_v2(total)
    return app.totals_v1(total)


def quarterly(rows):
    return section_total("new", rows)
