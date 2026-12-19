#!/usr/bin/env python3
"""weights-validate.py -- the ONE validation of benchmarks/selftest-weights.tsv (p380). Every reader of the file uses it
(selftest-weights-refresh.py, shard-model.py, time-budget-check.py) load it; evidence-record.sh --shard-plan keeps its awk reader (many selftests run
a lone copy of that script, so it cannot depend on a sibling file) with the SAME rule, pinned against this module by selftest-weights-refresh-selftest.sh.

A row is `suite<TAB>seconds`: exactly two fields, the seconds a plain non-negative decimal (no sign, exponent, inf or nan), and at least
MIN_WEIGHT -- a suite never costs 0 s, and a weight under 1 would make the LPT packing treat it as free. Blank and `#` lines are skipped.

CLI:  python3 -I -B scripts/weights-validate.py FILE    exit 0 valid; exit 2 and the reason on stderr for an unreadable or invalid file.
Import (by path, since `python3 -I` has no script dir on sys.path): load_weights(path) -> {suite: float}; raises ValueError.
"""
import re
import sys

MIN_WEIGHT = 1
NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")


def load_weights(path):
    rows = {}
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except OSError as e:
        raise ValueError("cannot read %s: %s" % (path, e))
    for n, raw in enumerate(lines, 1):
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        parts = raw.split("\t")
        if len(parts) != 2 or not parts[0] or not NUMBER.fullmatch(parts[1]):
            raise ValueError("%s:%d: malformed row: %s" % (path, n, raw))
        v = float(parts[1])
        if v != v or v in (float("inf"), float("-inf")):
            raise ValueError("%s:%d: non-finite weight: %s" % (path, n, raw))
        if v < MIN_WEIGHT:
            raise ValueError("%s:%d: weight below %d s (a suite never costs 0): %s" % (path, n, MIN_WEIGHT, raw))
        rows[parts[0]] = v
    return rows


def main(argv):
    if len(argv) != 1:
        print("usage: weights-validate.py FILE", file=sys.stderr)
        return 2
    try:
        load_weights(argv[0])
    except ValueError as e:
        print("weights-validate: " + str(e), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
