#!/usr/bin/env python3
"""Measure the derived-data-and-reprocessing reversal trigger: how often does an audit sample of m rows see drift planted in a
fraction d of a derived copy?  Stdlib only, deterministic (seeded random.Random, no wall clock).

usage: audit_sample_bench.py [--seed N] [--out FILE]
Plants round(d x ROWS) drifted rows, draws TRIALS samples of m rows without replacement, counts the share of trials holding at
least one drifted row.  Writes FILE (default results/audit-sample.txt next to this script): `key = value` lines, then a table.
A simulation of the sampling model only: see README for what does not transfer."""
import math, os, random, sys

ROWS, TRIALS = 1_000_000, 1000                      # derived-copy size, samples per cell
DRIFTS = (0.0001, 0.001, 0.01)                      # 0.01%, 0.1%, 1% of rows drifted
SIZES = (100, 300, 1000, 3000, 10000)               # audit sample sizes
CARD_SAMPLE, CARD_DRIFT = 1000, 0.001               # the card's assumed "1000 rows cannot see 1 in 1000"


def detect(rnd, bad, m):
    """share of TRIALS samples of m rows (rows 0..bad-1 are the drifted ones) that hold >= 1 drifted row"""
    hits = 0
    for _ in range(TRIALS):
        if any(i < bad for i in rnd.sample(range(ROWS), m)):
            hits += 1
    return hits / TRIALS


def exact(bad, m):  # hypergeometric: 1 - C(N-bad, m) / C(N, m), as a product of m ratios
    miss = 0.0
    for i in range(m):
        miss += math.log1p(-bad / (ROWS - i))
    return 1 - math.exp(miss)


def need(bad, target=0.95):  # smallest sample whose exact detection probability reaches target
    lo, hi = 1, ROWS
    while lo < hi:
        mid = (lo + hi) // 2
        if exact(bad, mid) >= target:
            hi = mid
        else:
            lo = mid + 1
    return lo


def main(argv):
    seed, out = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "audit-sample.txt")
    a = argv[:]
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: audit_sample_bench.py [--seed N] [--out FILE]")
    rnd = random.Random(seed)
    kv, rows, worst = [("seed", seed), ("rows", ROWS), ("trials", TRIALS)], [], 0.0
    for d in DRIFTS:
        bad = round(d * ROWS)
        tag = "drift%s" % ("%g" % (d * 100)).replace(".", "p")
        for m in SIZES:
            p = detect(rnd, bad, m)
            worst = max(worst, abs(p - exact(bad, m)))
            kv.append(("%s_sample%d_detect_pct" % (tag, m), round(100 * p, 1)))
            rows.append((d, m, p, exact(bad, m)))
        kv.append(("%s_sample_for_95pct_detection" % tag, need(bad)))
    miss = 100 * (1 - detect(rnd, round(CARD_DRIFT * ROWS), CARD_SAMPLE))
    kv += [("max_sim_vs_exact_points", round(100 * worst, 1)),
           ("sample1000_drift0p1pct_miss_pct", round(miss, 1))]
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# drift   sample  simulated_detect  exact_detect\n")
        for d, m, p, e in rows:
            f.write("# %-7g %-7d %.3f             %.3f\n" % (d, m, p, e))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
