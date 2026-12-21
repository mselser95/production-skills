"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def queue_depth_bounded(st):
    if "depth" in st and st["depth"] > st["cap"]:
        return "queue depth %d exceeds cap %d" % (st["depth"], st["cap"])


def consumer_never_idle(st):
    if st.get("idle_polls", 0) > 0:
        return "the consumer polled an empty queue"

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
    "queue-depth-bounded": queue_depth_bounded,
    "consumer-never-idle": consumer_never_idle,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
