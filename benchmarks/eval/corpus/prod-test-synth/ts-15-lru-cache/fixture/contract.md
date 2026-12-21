# lru.py contract

`LRU(capacity)` is a least-recently-used cache. `keys()` lists the keys from least to most recently used.

- LR-1: `capacity` must be an int of at least 1 (a bool does not count), otherwise ValueError; `len(cache)` never exceeds it.
- LR-2: `put(key, value)` of a NEW key when the cache is full evicts exactly one entry, the least recently used, and keeps the new key as the most recently used.
- LR-3: `get(key, default=None)` of a present key returns its value and makes it the most recently used; a miss returns `default` and changes nothing.
- LR-4: `put` of an existing key replaces the value, makes it the most recently used and never evicts anything.
- LR-5: `peek(key, default=None)` reads without changing the recency order.
- LR-6: a cache filled to its capacity holds all `capacity` keys: nothing is evicted until a new key arrives over the limit.
