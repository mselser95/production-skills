#!/usr/bin/env python3
"""spent.py <results.jsonl> [<task>=<max_budget_usd>]... -- USD spent so far, printed with 4 decimals (ext-ab.sh's cap check).

A cell whose cost_usd is missing or not a number (a timeout records None) is NOT free: it counts as its task's per-cell cap
(max_budget_usd), or as the largest cap given when the task is unknown, and is logged on stderr as `cost-unknown`.
A cost that is negative, NaN or infinite is invalid, never a credit: it counts at the same cap and is logged as `cost-invalid`.
Retry rows: two rows for one cell BOTH count (a retry was paid for; counting both is the safe direction -- never de-duplicate).
"""
import json
import math
import re
import sys


sys.dont_write_bytecode = True


# ascii_num: byte-identical to prereg.ascii_num and ledger.ascii_num (eval-cost-selftest compares them); a copy, because the suite runs this file stand-alone
def ascii_num(s, what, integer=False):
    """THE one parser of a numeric CLI/user value: ASCII digits only ([0-9]+ or [0-9]+.[0-9]+), so no sign, no whitespace, no inf/nan/exponent and no
    non-ASCII digits (Python's int()/float() accept Arabic-Indic digits). Every field is non-negative (a USD amount or a count). Raises ValueError."""
    if not isinstance(s, str) or not re.fullmatch(r"[0-9]+" if integer else r"[0-9]+(\.[0-9]+)?", s, re.ASCII):   # ASCII-GATE
        raise ValueError("%s must be a plain ASCII %s, got %r" % (what, "non-negative integer" if integer else "non-negative number (digits, optional .digits)", s))
    v = int(s) if integer else float(s)
    if not math.isfinite(v):
        raise ValueError("%s is not finite: %r" % (what, s))
    return v


def main(argv):
    if len(argv) < 2:
        print("usage: spent.py <results.jsonl> [task=cap]...", file=sys.stderr)
        return 2
    caps = {}
    for kv in argv[2:]:
        k, _, v = kv.rpartition("=")
        try:
            caps[k] = ascii_num(v, "cap for %s" % k)
        except ValueError as ex:
            print("spent: REFUSED -- %s" % ex, file=sys.stderr)
            return 2
    worst = max(caps.values()) if caps else 0.0
    t = 0.0
    try:
        for line in open(argv[1], encoding="utf-8"):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not isinstance(r, dict):
                continue
            c = r.get("cost_usd")
            if isinstance(c, (int, float)) and not isinstance(c, bool) and math.isfinite(c) and c >= 0:
                t += c
            else:
                cap = caps.get(r.get("task"), worst)
                t += cap
                kind = "cost-invalid" if isinstance(c, (int, float)) and not isinstance(c, bool) else "cost-unknown"
                print("ext-ab: %s %s %s rep %s counted at its cap USD %.4f" % (kind, r.get("task"), r.get("arm"), r.get("rep"), cap), file=sys.stderr)
    except OSError:
        pass
    print("%.4f" % t)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
