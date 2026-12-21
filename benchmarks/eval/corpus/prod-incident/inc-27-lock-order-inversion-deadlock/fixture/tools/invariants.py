"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def no_wait_cycle(st):
    waits, held = st.get("waits", {}), st.get("held", {})
    for t in waits:
        cur, seen = t, 0
        while cur in waits and seen <= len(waits):
            cur = held.get(waits[cur])
            seen += 1
            if cur == t:
                return "tasks wait on each other starting at %s" % t


def no_waiting(st):
    if st.get("waits"):
        return "a task is waiting for a lock"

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
    "no-wait-cycle": no_wait_cycle,
    "no-waiting": no_waiting,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
