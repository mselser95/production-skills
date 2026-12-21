# ranges.py contract

A range is a half-open integer pair (a, b) covering the integers a <= x < b.

- IM-1: `merge_ranges(ranges, gap=0)` returns the merged ranges as a list of (a, b) tuples sorted by start; ranges that overlap or touch ((1, 2) and (2, 3) give (1, 3)) are merged.
- IM-2: with `gap = g` two ranges are also merged when the hole between them is at most `g` wide: (1, 2) and (4, 6) merge for g = 2 and do not for g = 1.
- IM-3: an empty range (a == b) is dropped before merging; it neither appears in the result nor bridges a hole.
- IM-4: a range with a > b raises ValueError, and so does a negative `gap`.
- IM-5: the result does not depend on the order of the input, and merging the result again with the same gap changes nothing.
- IM-6: the output ranges are non-empty, sorted, and each starts more than `gap` after the previous one ends; a contained range never shrinks the one that contains it.
- IM-7: `total_covered(ranges)` is the number of integers covered by the union of the ranges (gap 0).
