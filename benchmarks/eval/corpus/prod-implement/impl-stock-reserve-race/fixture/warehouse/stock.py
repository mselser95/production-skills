"""Reservation of remaining stock."""


class Stock:
    def __init__(self, store):
        self._store = store

    def reserve(self, sku, qty):
        have = self._store.get(sku)
        if have is None or have < qty:
            return False
        self._store.set(sku, have - qty)
        return True

    def release(self, sku, qty):
        have = self._store.get(sku) or 0
        self._store.set(sku, have + qty)
        return have + qty
