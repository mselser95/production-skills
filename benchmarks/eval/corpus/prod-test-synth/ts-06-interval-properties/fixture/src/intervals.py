"""Merge integer intervals."""


def merge(intervals):
    """intervals: iterable of (a, b) with a <= b. Returns the sorted, merged list."""
    out = []
    for a, b in sorted(intervals):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out
