import json
import os

_PATH = os.path.join(os.path.dirname(__file__), "registries", "flags.json")


def enabled(flag_id):
    for f in json.load(open(_PATH))["flags"]:
        if f["id"] == flag_id:
            return f["state"] == "on"
    raise KeyError(flag_id)
