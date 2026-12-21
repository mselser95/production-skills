"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""

def no_plaintext_send(st):
    if st.get("plain"):
        return "message %s was sent in plaintext" % st["plain"][0]


def no_send_refused(st):
    if st.get("refused", 0) > 0:
        return "a send was refused"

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
    "no-plaintext-send": no_plaintext_send,
    "no-send-refused": no_send_refused,
    "one-charge-per-order": one_charge_per_order,
    "no-overlapping-leases": no_overlapping_leases,
    "delivery-exactly-once": delivery_exactly_once,
}
