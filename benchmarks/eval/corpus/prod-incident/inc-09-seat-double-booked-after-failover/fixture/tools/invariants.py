"""Invariants over a service's state dict. Each returns None or a reason. A state without the keys it needs is not a violation."""


def no_double_booked_seat(st):
    for s, v in st.get("bookings", {}).items():
        if len(v) > 1:
            return "seat %s booked by %s at once" % (s, ",".join(v))


def seat_never_reassigned(st):
    for s, v in st.get("assigned", {}).items():
        if len(v) > 1:
            return "seat %s went to %d different users" % (s, len(v))


INVARIANTS = {
    "no-double-booked-seat": no_double_booked_seat,
    "seat-never-reassigned": seat_never_reassigned,
}
