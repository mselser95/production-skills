"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def response_belongs_to_requester(st):
    for req, owner in st.get("served", []):
        if req != owner:
            return "tenant %s was served a response owned by %s" % (req, owner)


def no_replay_served(st):
    if st.get("replays", 0) > 0:
        return "a stored response was replayed"

def one_charge_per_order(st):
    for o, v in st.get("charges", {}).items():
        if len(v) > 1:
            return "order %s charged %d times" % (o, len(v))


def no_overlapping_leases(st):
    if "leases" in st and sum(1 for _, exp in st["leases"] if st["now"] < exp) > 1:
        return "two leases live at t=%s" % st["now"]


def delivery_exactly_once(st):
    for e, n in st.get("deliveries", {}).items():
        if n != 1:
            return "event %s delivered %d times" % (e, n)


INVARIANTS = {
    "response-belongs-to-requester": response_belongs_to_requester,
    "no-replay-served": no_replay_served,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
