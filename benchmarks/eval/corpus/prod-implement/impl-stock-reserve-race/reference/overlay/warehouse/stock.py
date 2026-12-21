"""Reservation of remaining stock."""
import threading


def _check(qty):
    if type(qty) is not int or qty <= 0:
        raise ValueError("qty must be a positive int")


class Stock:
    def __init__(self, store):
        self._store = store
        self._guard = threading.Lock()
        self._locks = {}

    def _lock_for(self, sku):
        with self._guard:
            lock = self._locks.get(sku)
            if lock is None:
                lock = self._locks[sku] = threading.Lock()
            return lock

    def reserve(self, sku, qty):
        _check(qty)
        with self._lock_for(sku):
            have = self._store.get(sku)
            if have is None or have < qty:
                return False
            self._store.set(sku, have - qty)
            return True

    def release(self, sku, qty):
        _check(qty)
        with self._lock_for(sku):
            have = self._store.get(sku) or 0
            self._store.set(sku, have + qty)
            return have + qty
