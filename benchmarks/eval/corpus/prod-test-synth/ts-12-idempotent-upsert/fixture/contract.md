# upsert.py contract

`Store.upsert(key, value, version, request_id)` writes a versioned row for a retrying client and returns one of the strings "created", "updated", "unchanged" or "stale". `Store.get(key)` returns `(value, version)` or None. `Conflict` is the module's exception.

- UP-1: the first upsert of a key stores it and returns "created".
- UP-2: a `request_id` that already completed (returned an outcome) returns that same outcome again without touching any state, whatever the new arguments are. The replay check comes before every other check.
- UP-3: for an existing key, a higher version replaces the row and returns "updated"; the same version with an equal value returns "unchanged"; a lower version leaves the row alone and returns "stale".
- UP-4: the same version with a different value raises `Conflict` and leaves the row alone.
- UP-5: `version` must be an int of at least 1 (a bool does not count); otherwise ValueError.
- UP-6: a call that raised (ValueError or Conflict) is not remembered under its `request_id`: retrying that id later is evaluated afresh.
