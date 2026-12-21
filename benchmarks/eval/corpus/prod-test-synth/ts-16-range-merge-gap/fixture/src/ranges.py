"""Merge half-open integer ranges, with an optional tolerated gap."""


def merge_ranges(ranges, gap=0):
    if gap < 0:
        raise ValueError("negative gap")
    items = []
    for a, b in ranges:
        if a > b:
            raise ValueError("range with a > b")
        if a < b:
            items.append((a, b))
    items.sort()
    out = []
    for a, b in items:
        if out and a - out[-1][1] <= gap:
            if b > out[-1][1]:
                out[-1] = (out[-1][0], b)
        else:
            out.append((a, b))
    return out


def total_covered(ranges):
    return sum(b - a for a, b in merge_ranges(ranges))
