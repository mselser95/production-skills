# report.py contract

`build_report(events, clock, new_id)`: events is a list of (kind, amount). `id` comes from `new_id()` and `generated_at` from `clock()`;
nothing else is time- or id-dependent.

- RP-1: `totals` (the per-kind sums) does not depend on the order of the events.
- RP-2: appending an event with amount 0 for a kind already present leaves `totals` unchanged.
- RP-3: `count` equals the number of events, zero-amount events included.
- RP-4: two reports of the same events differ ONLY in `id` and `generated_at` (they come from the injected ports).
