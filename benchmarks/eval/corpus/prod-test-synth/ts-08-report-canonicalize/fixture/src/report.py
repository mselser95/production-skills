"""Summarise events into a report stamped by an injected clock and id source."""


def build_report(events, clock, new_id):
    totals = {}
    for kind, amount in events:
        totals[kind] = totals.get(kind, 0) + amount
    return {"id": new_id(), "generated_at": clock(), "totals": totals, "count": len(events)}
