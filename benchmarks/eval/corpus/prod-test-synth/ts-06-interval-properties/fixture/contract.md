# intervals.py contract

`merge` takes closed integer intervals (a, b), a <= b, and returns the merged list.

- IV-1: the result is sorted by start and each start is strictly greater than the previous end (touching intervals such as (1, 2) and (2, 3) are merged).
- IV-2: coverage is preserved: an integer lies in some input interval if and only if it lies in some output interval.
- IV-3: merge is idempotent: merge(merge(x)) == merge(x).
- IV-4: the order of the input list does not change the result.
- IV-5: merge([]) == [].
