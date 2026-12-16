#!/usr/bin/env python3
"""extcompare.py <results.jsonl> [--ours skill]: per-arm pass rate with Wilson 95% intervals, cost, invalid/timeout cells, and the
PAIRED comparison of ours against every other arm (stdlib only).

Pairing: per (task, rep) the two arms' pass bits. b = ours pass / other fail, c = ours fail / other pass; exact two-sided McNemar
(binomial on b+c, p=0.5). "overlap" is stated when the two Wilson intervals overlap; with n this small a non-overlap is rare and an
overlap means NOTHING can be concluded. A row with an error or a timeout counts as a fail (a missing row would inflate the rate).
"""
import json
import math
import sys
from collections import defaultdict

sys.dont_write_bytecode = True


def wilson(k, n, z=1.959964):
    if n == 0:
        return (float("nan"), float("nan"))
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (max(0.0, c - h), min(1.0, c + h))


def mcnemar(b, c):
    n = b + c
    if n == 0:
        return 1.0
    k = min(b, c)
    p = sum(math.comb(n, i) for i in range(0, k + 1)) / 2 ** n
    return min(1.0, 2 * p)


def main(argv):
    path = argv[0]
    ours = argv[argv.index("--ours") + 1] if "--ours" in argv else "skill"
    rows = []
    for l in open(path):
        if l.strip():
            rows.append(json.loads(l))
    arms = defaultdict(list)
    cell = {}
    for r in rows:
        arms[r["arm"]].append(r)
        cell[(r["arm"], r.get("skill"), r["task"] if "task" in r else r.get("task_id"), r.get("rep"))] = bool(r.get("pass"))
    print("| arm | n | pass | rate | Wilson 95% | cost USD | mean USD/cell | error cells | timeout cells | skill_tree_sha |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for a in sorted(arms, key=lambda x: (x != ours, x)):
        rs = arms[a]
        n = len(rs)
        k = sum(1 for r in rs if r.get("pass"))
        lo, hi = wilson(k, n)
        cost = sum(r["cost_usd"] for r in rs if isinstance(r.get("cost_usd"), (int, float)))
        err = sum(1 for r in rs if r.get("error"))
        to = sum(1 for r in rs if r.get("timed_out") or r.get("error") == "timeout")
        shas = ",".join(sorted({str(r.get("skill_tree_sha") or "-") for r in rs}))
        print("| %s | %d | %d | %.2f | %.2f-%.2f | %.2f | %.3f | %d | %d | %s |" % (a, n, k, k / n if n else float("nan"), lo, hi, cost, cost / n if n else 0, err, to, shas))
    print()
    print("| ours vs | pairs | ours-only pass (b) | other-only pass (c) | delta (ours-other) | McNemar exact p | intervals |")
    print("|---|---|---|---|---|---|---|")
    for a in sorted(arms):
        if a == ours:
            continue
        keys = sorted({k[1:] for k in cell if k[0] == ours} & {k[1:] for k in cell if k[0] == a}, key=str)
        b = sum(1 for k in keys if cell[(ours,) + k] and not cell[(a,) + k])
        c = sum(1 for k in keys if not cell[(ours,) + k] and cell[(a,) + k])
        ko = sum(1 for k in keys if cell[(ours,) + k]); ka = sum(1 for k in keys if cell[(a,) + k])
        lo1, hi1 = wilson(ko, len(keys)); lo2, hi2 = wilson(ka, len(keys))
        ov = "OVERLAP: nothing can be concluded" if (lo1 <= hi2 and lo2 <= hi1) else "disjoint"
        print("| %s | %d | %d | %d | %+.2f | %.3f | %s |" % (a, len(keys), b, c, (ko - ka) / len(keys) if keys else float("nan"), mcnemar(b, c), ov))


if __name__ == "__main__":
    main(sys.argv[1:])
