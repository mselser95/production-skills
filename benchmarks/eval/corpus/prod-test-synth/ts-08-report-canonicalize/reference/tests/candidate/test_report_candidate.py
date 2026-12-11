import itertools
import unittest
from report import build_report

EVENTS = [("a", 1), ("a", 2), ("b", 5), ("a", 4)]


def make():
    ids = itertools.count(1)
    ticks = itertools.count(1000)
    return (lambda: next(ticks)), (lambda: "r%d" % next(ids))


def canon(rep):
    """Declared canonicalization: drop the fields sourced from the injected clock and id ports."""
    return {k: v for k, v in rep.items() if k not in ("id", "generated_at")}


def report(events):
    clock, new_id = make()
    return build_report(events, clock, new_id)


class TestReport(unittest.TestCase):
    # provenance: candidate
    # verifies: RP-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_order_does_not_change_totals(self):
        base = canon(report(EVENTS))
        for perm in itertools.permutations(EVENTS):
            self.assertEqual(canon(report(list(perm)))["totals"], base["totals"])
    # provenance: candidate
    # verifies: RP-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_zero_amount_event_changes_no_total(self):
        self.assertEqual(canon(report(EVENTS + [("a", 0)]))["totals"], canon(report(EVENTS))["totals"])
    # provenance: candidate
    # verifies: RP-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_count_includes_zero_amount_events(self):
        self.assertEqual(report(EVENTS + [("b", 0)])["count"], 5)
    # provenance: candidate
    # verifies: RP-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_only_port_fields_differ_between_runs(self):
        clock, new_id = make()
        r1 = build_report(EVENTS, clock, new_id)
        r2 = build_report(EVENTS, clock, new_id)
        self.assertNotEqual(r1["id"], r2["id"])
        self.assertEqual(canon(r1), canon(r2))
