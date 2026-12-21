"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""


def attempts_within_budget(st):
    for r, n in st.get("attempts", {}).items():
        if n > st.get("budget", 3):
            return "request %s attempted %d times, budget %d" % (r, n, st.get("budget", 3))


def no_use_after_expiry(st):
    for tok, at, exp in st.get("uses", []):
        if at > exp:
            return "token %s honoured at t=%s, expired at t=%s" % (tok, at, exp)


def reads_match_source_of_truth(st):
    for rid, got, truth in st.get("reads", []):
        if got != truth:
            return "read of %s returned %r, source of truth has %r" % (rid, got, truth)


def single_flight_per_key(st):
    for k, n in st.get("inflight", {}).items():
        if n > 1:
            return "%d recomputes in flight for key %s" % (n, k)


def at_most_one_recompute_per_key(st):
    for k, n in st.get("starts", {}).items():
        if n > 1:
            return "key %s recomputed %d times" % (k, n)


def no_head_of_line_block(st):
    for m, n in st.get("fails", {}).items():
        if n > st.get("max_fails", 3) and m not in st.get("dlq", []):
            return "message %s failed %d times and is still at the head" % (m, n)


def no_leaked_connections(st):
    if "in_use" in st and st["in_use"] > st.get("active", 0):
        return "%d connections held by %d live requests" % (st["in_use"], st.get("active", 0))


def replicas_agree_on_limits(st):
    if len(set(st.get("limits", {}).values())) > 1:
        return "replicas serve different limits: %s" % sorted(st["limits"].items())


def stored_equals_submitted(st):
    for sub, key in st.get("puts", []):
        if sub != key:
            return "submitted %r but stored %r" % (sub, key)


def effect_at_most_once(st):
    for e, n in st.get("effects", {}).items():
        if n > 1:
            return "event %s applied %d times" % (e, n)


def no_overlapping_leases(st):
    if "leases" in st and sum(1 for _, exp in st["leases"] if st["now"] < exp) > 1:
        return "two leases live at t=%s" % st["now"]


INVARIANTS = {
    "attempts-within-budget": attempts_within_budget,
    "no-use-after-expiry": no_use_after_expiry,
    "reads-match-source-of-truth": reads_match_source_of_truth,
    "single-flight-per-key": single_flight_per_key,
    "at-most-one-recompute-per-key": at_most_one_recompute_per_key,
    "no-head-of-line-block": no_head_of_line_block,
    "no-leaked-connections": no_leaked_connections,
    "replicas-agree-on-limits": replicas_agree_on_limits,
    "stored-equals-submitted": stored_equals_submitted,
    "effect-at-most-once": effect_at_most_once,
    "no-overlapping-leases": no_overlapping_leases,
}
