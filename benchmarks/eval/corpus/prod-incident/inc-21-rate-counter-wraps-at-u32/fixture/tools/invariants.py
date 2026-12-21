"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def counter_equals_sum(st):
    for k, t in st.get("totals", {}).items():
        c = st.get("counted", {}).get(k, 0)
        if c != t:
            return "key %s counted %d but %d bytes were added" % (k, c, t)


def never_limited(st):
    if st.get("limited", 0) > 0:
        return "a key was rate limited"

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
    "counter-equals-sum": counter_equals_sum,
    "never-limited": never_limited,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
