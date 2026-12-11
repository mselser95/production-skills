# ledger.py contract

- LG-1: applying an event id that was already applied returns "duplicate" and changes no balance.
- LG-2: every successful `apply` conserves `total()`.
- LG-3: an `apply` that raises InsufficientFunds changes no balance and does NOT record the event id: the same id can be
  applied later once funds exist.
- LG-4: a non-positive amount raises ValueError and changes nothing.
