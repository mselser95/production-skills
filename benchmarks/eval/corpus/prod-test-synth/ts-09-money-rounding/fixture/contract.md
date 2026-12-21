# money.py contract

Amounts are integer cents. `to_cents` and `allocate` are the only public functions.

- MR-1: `to_cents(s)` parses a decimal string and rounds to whole cents with round-half-to-even (banker's rounding): "0.125" is 12 cents, "0.135" is 14.
- MR-2: `to_cents` is exact for amounts that need no rounding, for negatives, and for exponent notation: "12.34" is 1234, "-1.50" is -150, "1e2" is 10000.
- MR-3: `to_cents` raises ValueError for anything that is not a finite decimal number: "", "abc", "NaN", "Infinity", "-Infinity", None.
- MR-4: `allocate(total, weights)` splits `total` cents across the weights: the shares sum to `total` exactly, and each share is either floor or ceil of `total * w / sum(weights)`. A zero weight always gets 0.
- MR-5: largest-remainder rule: the cents left after the floors go one each to the largest fractional remainders; equal remainders go to the lower index first. `allocate(100, [1, 1, 1])` is [34, 33, 33].
- MR-6: `allocate` raises ValueError for a negative total, an empty weight list, a negative weight, or weights that sum to zero. A zero weight next to a positive one is allowed.
