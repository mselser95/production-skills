"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def batch_all_or_nothing(st):
    for b, n in st.get("size", {}).items():
        r = st.get("rows", {}).get(b, 0)
        if 0 < r < n:
            return "batch %s committed %d of %d rows" % (b, r, n)


def no_empty_batch(st):
    for b, n in st.get("size", {}).items():
        if n == 0:
            return "batch %s is empty" % b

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
    "batch-all-or-nothing": batch_all_or_nothing,
    "no-empty-batch": no_empty_batch,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
