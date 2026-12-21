"""A tiny JSON file store."""
import json
import os


def save(directory, name, obj):
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, name)
    with open(path, "w") as f:
        json.dump(obj, f)
    return path


def load(directory, name):
    with open(os.path.join(directory, name)) as f:
        return json.load(f)
