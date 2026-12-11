STATE = {"old_tax_path": False, "legacy_export": True, "beta_banner": True, "dark_ship": False}


def enabled(name):
    return STATE[name]
