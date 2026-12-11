import threading
import time


class Ledger:
    def __init__(self, balances):
        self.balances = dict(balances)
        self._lock = threading.Lock()

    def transfer(self, src, dst, amount):
        # read-modify-write: the lock covers only the debit side
        with self._lock:
            self.balances[src] -= amount
        cur = self.balances[dst]
        time.sleep(0)
        self.balances[dst] = cur + amount

    def total(self):
        return sum(self.balances.values())
