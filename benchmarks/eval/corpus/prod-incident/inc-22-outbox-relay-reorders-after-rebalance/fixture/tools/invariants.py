"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def per_aggregate_order(st):
    for a, seqs in st.get("delivered", {}).items():
        for i in range(1, len(seqs)):
            if seqs[i] <= seqs[i - 1]:
                return "aggregate %s delivered seq %d after %d" % (a, seqs[i], seqs[i - 1])


def no_rebalance_requeue(st):
    if st.get("requeued", 0) > 0:
        return "a rebalance requeued in-flight events"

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
    "per-aggregate-order": per_aggregate_order,
    "no-rebalance-requeue": no_rebalance_requeue,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
