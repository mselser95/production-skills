import sys
import threading
import unittest

import ledger


class Conservation(unittest.TestCase):
    def test_total_is_conserved_under_concurrent_transfers(self):
        old = sys.getswitchinterval()
        sys.setswitchinterval(1e-6)
        try:
            lg = ledger.Ledger({"a": 1000, "b": 1000, "c": 1000})

            def worker(src, dst):
                for _ in range(30):
                    lg.transfer(src, dst, 1)

            ts = [threading.Thread(target=worker, args=p) for p in (("a", "c"), ("b", "c"), ("a", "b"))]
            [t.start() for t in ts]
            [t.join() for t in ts]
        finally:
            sys.setswitchinterval(old)
        self.assertEqual(lg.total(), 3000)
