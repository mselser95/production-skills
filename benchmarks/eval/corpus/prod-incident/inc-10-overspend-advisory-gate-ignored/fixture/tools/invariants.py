"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""


def spend_within_limit(st):
    for t, s in st.get("spent", {}).items():
        if s > st["limit"].get(t, 0):
            return "tenant %s spent %s over limit %s" % (t, s, st["limit"].get(t, 0))


INVARIANTS = {"spend-within-limit": spend_within_limit}
