import random
import unittest
from datetime import date, datetime, timedelta
from localdays import (bucket_counts, day_length_hours, days_in_range, local_date,
                       local_day_bounds, offset_at)


class TestLocalDays(unittest.TestCase):
    # provenance: candidate
    # verifies: DS-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_transition_days_in_two_years(self):
        for d, want in [(date(2026, 3, 8), 23), (date(2026, 11, 1), 25), (date(2025, 3, 9), 23), (date(2025, 11, 2), 25)]:
            self.assertEqual(day_length_hours(d), want, d)

    # provenance: candidate
    # verifies: DS-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_ordinary_days_are_24(self):
        for d in [date(2026, 3, 7), date(2026, 3, 9), date(2026, 7, 4), date(2026, 10, 31), date(2026, 11, 2), date(2026, 1, 1), date(2026, 3, 1)]:
            self.assertEqual(day_length_hours(d), 24, d)

    # provenance: candidate
    # verifies: DS-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_days_tile_the_year(self):
        total = 0
        for d in days_in_range(date(2026, 1, 1), date(2026, 12, 31)):
            s, e = local_day_bounds(d)
            self.assertEqual(e, local_day_bounds(d + timedelta(days=1))[0])
            total += (e - s) // timedelta(hours=1)
        self.assertEqual(total, 365 * 24)

    # provenance: candidate
    # verifies: DS-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_offset_at_the_edges(self):
        start, end = datetime(2026, 3, 8, 7), datetime(2026, 11, 1, 6)
        one = timedelta(seconds=1)
        self.assertEqual(offset_at(start - one), timedelta(hours=-5))
        self.assertEqual(offset_at(start), timedelta(hours=-4))
        self.assertEqual(offset_at(end - one), timedelta(hours=-4))
        self.assertEqual(offset_at(end), timedelta(hours=-5))
        self.assertEqual(offset_at(datetime(2026, 1, 15)), timedelta(hours=-5))
        self.assertEqual(offset_at(datetime(2026, 7, 15)), timedelta(hours=-4))

    # provenance: candidate
    # verifies: DS-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_local_date_at_midnight_edges(self):
        self.assertEqual(local_date(datetime(2026, 7, 1, 4, 0, 0)), date(2026, 7, 1))
        self.assertEqual(local_date(datetime(2026, 7, 1, 3, 59, 59)), date(2026, 6, 30))
        self.assertEqual(local_date(datetime(2026, 1, 1, 5, 0, 0)), date(2026, 1, 1))
        self.assertEqual(local_date(datetime(2026, 1, 1, 4, 59, 59)), date(2025, 12, 31))

    # provenance: candidate
    # verifies: DS-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_fall_back_day_holds_both_1_30_instants(self):
        self.assertEqual(local_date(datetime(2026, 11, 1, 5, 30)), date(2026, 11, 1))
        self.assertEqual(local_date(datetime(2026, 11, 1, 6, 30)), date(2026, 11, 1))
        self.assertEqual(local_date(datetime(2026, 11, 2, 4, 59, 59)), date(2026, 11, 1))
        self.assertEqual(local_date(datetime(2026, 11, 2, 5, 0, 0)), date(2026, 11, 2))

    # provenance: candidate
    # verifies: DS-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_every_instant_is_inside_its_day(self):
        rng = random.Random(1111)
        near = [datetime(2026, 3, 8, 7), datetime(2026, 11, 1, 6), datetime(2025, 3, 9, 7), datetime(2025, 11, 2, 6)]
        for _ in range(600):
            base = rng.choice(near + [datetime(2026, 1, 1), datetime(2026, 7, 1)])
            u = base + timedelta(seconds=rng.randint(-3 * 86400, 3 * 86400))
            s, e = local_day_bounds(local_date(u))
            self.assertTrue(s <= u < e, u)

    # provenance: candidate
    # verifies: DS-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_bucket_counts(self):
        instants = [datetime(2026, 7, 1, 3, 59, 59), datetime(2026, 7, 1, 4, 0, 0), datetime(2026, 7, 2, 3, 59, 59), datetime(2026, 7, 2, 4, 0, 0)]
        got = bucket_counts(instants)
        self.assertEqual(got, {date(2026, 6, 30): 1, date(2026, 7, 1): 2, date(2026, 7, 2): 1})
        self.assertEqual(bucket_counts([]), {})

    # provenance: candidate
    # verifies: DS-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_days_in_range(self):
        self.assertEqual(days_in_range(date(2026, 3, 7), date(2026, 3, 7)), [date(2026, 3, 7)])
        self.assertEqual(days_in_range(date(2026, 2, 27), date(2026, 3, 2)),
                         [date(2026, 2, 27), date(2026, 2, 28), date(2026, 3, 1), date(2026, 3, 2)])
        self.assertEqual(days_in_range(date(2026, 3, 8), date(2026, 3, 7)), [])
