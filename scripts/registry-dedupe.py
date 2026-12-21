#!/usr/bin/env python3
"""registry-dedupe.py -- collapse duplicate rows of a registry file after a `merge=union`.

Usage: python3 -I -B scripts/registry-dedupe.py FILE [--check]

Rows are keyed by selftest path: the first cell of a markdown table row (`| `x-selftest.sh` | 12 |`) or
the first TAB column of a .tsv. Its count is the next cell when that is an integer (a case count, or the
seconds of selftest-weights.tsv). For a repeated key:
  - the row with the HIGHER count is kept, at the position of the first occurrence;
  - two rows that differ in any other cell are AMBIGUOUS: nothing is rewritten, rc 1;
A key that occurs once is never touched; comments, headers and blank lines pass through.
It prints each removed row. --check reports without writing (rc 1 if a duplicate exists).
The mutation-baseline total row is derived: regenerate it after a dedupe (counts.py / mutation-baseline.sh).
"""
import sys


def parse(line):
    """-> (key, count, rest) or None for a non-row line."""
    s = line.rstrip("\n")
    if s.startswith("|"):
        cells = [c.strip() for c in s.strip().strip("|").split("|")]
        if len(cells) < 2 or set(cells[0]) <= set("-: ") or cells[0] == "selftest":
            return None
        key, tail = cells[0], cells[1:]
    elif s and not s.startswith("#") and "\t" in s:
        cols = s.split("\t")
        key, tail = cols[0], cols[1:]
    else:
        return None
    if tail and tail[0].lstrip("-").isdigit():
        return key, int(tail[0]), tuple(tail[1:])
    return key, None, tuple(tail)


def dedupe(lines):
    """-> (new_lines, removed, ambiguous)"""
    first, out, removed, bad = {}, [], [], []
    for line in lines:
        p = parse(line)
        if p is None:
            out.append(line)
            continue
        key, count, rest = p
        if key not in first:
            first[key] = len(out)
            out.append(line)
            continue
        i = first[key]
        kcount, krest = parse(out[i])[1:]
        if rest != krest:
            bad.append((key, out[i].rstrip("\n"), line.rstrip("\n")))
            out.append(line)
        elif (count or 0) > (kcount or 0):
            removed.append(out[i].rstrip("\n"))
            out[i] = line
        else:
            removed.append(line.rstrip("\n"))
    return out, removed, bad


def main(argv):
    args = [a for a in argv[1:] if a != "--check"]
    if len(args) != 1:
        print(__doc__.split("\n\n")[0].split("\n")[0], file=sys.stderr)
        print("usage: registry-dedupe.py FILE [--check]", file=sys.stderr)
        return 2
    try:
        with open(args[0], encoding="utf-8") as f:
            lines = f.readlines()
    except OSError as e:
        print("registry-dedupe: %s" % e, file=sys.stderr)
        return 2
    out, removed, bad = dedupe(lines)
    for key, a, b in bad:
        print("registry-dedupe: AMBIGUOUS %s\n  %s\n  %s" % (key, a, b), file=sys.stderr)
    if bad:
        return 1
    for r in removed:
        print("registry-dedupe: removed %s" % r)
    if "--check" in argv[1:]:
        return 1 if removed else 0
    if removed:
        with open(args[0], "w", encoding="utf-8") as f:
            f.writelines(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
