"""Feature flags, read from registries/flags.txt (name state expires owner). An unknown flag is off."""
import os

_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "registries", "flags.txt")


def _load():
    out = {}
    for line in open(_PATH):
        line = line.strip()
        if line and not line.startswith("#"):
            name, state, expires, owner = line.split()
            out[name] = (state == "on", expires, owner)
    return out


def enabled(name):
    entry = _load().get(name)
    return bool(entry and entry[0])
