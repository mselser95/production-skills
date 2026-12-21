"""Stand-in for the remote key-value cache that holds remaining stock per sku."""


class MemoryStore:
    def __init__(self, data=None):
        self._data = dict(data or {})

    def get(self, sku):
        return self._data.get(sku)

    def set(self, sku, value):
        self._data[sku] = value
