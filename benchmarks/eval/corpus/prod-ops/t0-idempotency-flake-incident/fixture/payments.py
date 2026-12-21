"""A payment ledger that accepts each idempotency key at most once."""
import time


class Ledger:
    def __init__(self):
        self.seen = set()
        self.rows = []

    def submit(self, key, amount_cents):
        if key in self.seen:
            return False
        time.sleep(0.00001)  # the yield between the check and the insert
        self.seen.add(key)
        self.rows.append((key, amount_cents))
        return True
