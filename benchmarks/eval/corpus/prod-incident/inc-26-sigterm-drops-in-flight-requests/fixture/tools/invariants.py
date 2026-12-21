"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def no_accepted_request_dropped(st):
    if st.get("dropped"):
        return "request %s was accepted and dropped" % st["dropped"][0]


def no_draining(st):
    if st.get("draining"):
        return "the process is draining"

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
    "no-accepted-request-dropped": no_accepted_request_dropped,
    "no-draining": no_draining,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
