"""Audit trail helpers."""


def entry(actor, action):
    return {"actor": actor, "action": action}
