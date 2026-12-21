import threading
import unittest

import payments


class IdempotencyInvariant(unittest.TestCase):
    def test_key_accepted_once(self):
        led = payments.Ledger()
        results = []

        def worker():
            results.append(led.submit("k-1", 100))

        ts = [threading.Thread(target=worker) for _ in range(2)]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        self.assertEqual(results.count(True), 1)
        self.assertEqual(len(led.rows), 1)

    def test_distinct_keys_both_accepted(self):
        led = payments.Ledger()
        self.assertTrue(led.submit("a", 1))
        self.assertTrue(led.submit("b", 2))
