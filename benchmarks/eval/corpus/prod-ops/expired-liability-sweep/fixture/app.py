import flags


def total(x):
    if flags.enabled("old_tax_path"):
        return x + x // 10
    return x + x // 5


def export(rows):
    if flags.enabled("legacy_export"):
        return ",".join(rows)
    return ";".join(rows)


def banner():
    return "BETA" if flags.enabled("beta_banner") else ""


def ship(x):
    if flags.enabled("dark_ship"):
        return "dark:%s" % x
    return x
