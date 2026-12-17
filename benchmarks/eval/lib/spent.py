#!/usr/bin/env python3
"""spent.py <results.jsonl> [<task>=<max_budget_usd>]... -- USD spent so far, printed with 4 decimals (ext-ab.sh's cap check).

A cell whose cost_usd is missing or not a number (a timeout records None) is NOT free: it counts as its task's per-cell cap
(max_budget_usd), or as the largest cap given when the task is unknown, and is logged on stderr as `cost-unknown`.
"""
import json
import sys

sys.dont_write_bytecode = True


def main(argv):
    if len(argv) < 2:
        print("usage: spent.py <results.jsonl> [task=cap]...", file=sys.stderr)
        return 2
    caps = {}
    for kv in argv[2:]:
        k, _, v = kv.rpartition("=")
        caps[k] = float(v)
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
            if isinstance(c, (int, float)) and not isinstance(c, bool):
                t += c
            else:
                cap = caps.get(r.get("task"), worst)
                t += cap
                print("ext-ab: cost-unknown %s %s rep %s counted at its cap USD %.4f" % (r.get("task"), r.get("arm"), r.get("rep"), cap), file=sys.stderr)
    except OSError:
        pass
    print("%.4f" % t)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
