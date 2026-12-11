"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""


def one_charge_per_order(st):
    for o, v in st.get("charges", {}).items():
        if len(v) > 1:
            return "order %s charged %d times" % (o, len(v))


def cache_not_older_than_db(st):
    for k, v in st.get("cache", {}).items():
        if st["db"].get(k) != v:
            return "cache has %s=%r, db has %r" % (k, v, st["db"].get(k))


def usage_equals_grants(st):
    for t, g in st.get("granted", {}).items():
        if st["usage"].get(t, 0) != g:
            return "tenant %s usage %s but granted %s" % (t, st["usage"].get(t, 0), g)


def no_overlapping_leases(st):
    if "leases" in st and sum(1 for _, exp in st["leases"] if st["now"] < exp) > 1:
        return "two leases live at t=%s" % st["now"]


def effect_at_most_once(st):
    for e, n in st.get("effects", {}).items():
        if n > 1:
            return "event %s applied %d times" % (e, n)


def delivery_exactly_once(st):
    for e, n in st.get("deliveries", {}).items():
        if n != 1:
            return "event %s delivered %d times" % (e, n)


INVARIANTS = {
    "one-charge-per-order": one_charge_per_order,
    "cache-not-older-than-db": cache_not_older_than_db,
    "usage-equals-grants": usage_equals_grants,
    "no-overlapping-leases": no_overlapping_leases,
    "effect-at-most-once": effect_at_most_once,
    "delivery-exactly-once": delivery_exactly_once,
}
