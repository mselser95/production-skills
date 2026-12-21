"""Reservation of remaining stock."""
import threading


class Stock:
    def __init__(self, store):
        self._store = store
        self._lock = threading.Lock()

    def reserve(self, sku, qty):
        if type(qty) is not int or qty <= 0:
            raise ValueError("qty must be a positive int")
        with self._lock:
            have = self._store.get(sku)
            if have is None or have < qty:
                return False
            self._store.set(sku, have - qty)
            return True

    def release(self, sku, qty):
        have = self._store.get(sku) or 0
        self._store.set(sku, have + qty)
        return have + qty
