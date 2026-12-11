# pricing.py contract

- PR-1: with a discount of 0 the net price equals the list price.
- PR-2: the net price is never negative and never above the list price; a 100 percent discount gives 0.
- PR-3: a discount below 0 or above 100 raises ValueError.
- PR-4: how fractional cents are rounded: UNDECIDED, pending a finance ruling. No clause yet.
