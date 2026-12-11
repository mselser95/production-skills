# amounts.py contract

`parse_amount(text)` returns integer cents or raises `AmountError` whose `.code` tells the caller which rule failed.
Callers branch on the code (an operator sees a different message for each), so the three codes must stay distinguishable.

- AM-1: a blank or whitespace-only string raises AmountError with code "EMPTY".
- AM-2: text that is not a plain non-negative decimal with at most 2 fractional digits (letters, a sign, 3+ decimals) raises code "FORMAT".
- AM-3: a value above 1,000,000.00 raises code "RANGE"; exactly 1,000,000.00 is accepted.
- AM-4: a valid string returns the exact integer cents ("7" is 700, "12.5" is 1250, "0.05" is 5).
