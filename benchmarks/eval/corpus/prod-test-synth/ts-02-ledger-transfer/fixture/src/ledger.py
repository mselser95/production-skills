"""In-memory ledger applying idempotent transfer events."""


class InsufficientFunds(Exception):
    pass


class Ledger:
    def __init__(self, balances):
        self.balances = dict(balances)
        self._seen = set()

    def total(self):
        return sum(self.balances.values())

    def apply(self, event_id, src, dst, amount):
        if event_id in self._seen:
            return "duplicate"
        if amount <= 0:
            raise ValueError("amount must be positive")
        if self.balances[src] < amount:
            raise InsufficientFunds(src)
        self.balances[src] -= amount
        self.balances[dst] += amount
        self._seen.add(event_id)
        return "applied"
