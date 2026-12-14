#!/usr/bin/env python3
"""Measure the idempotency-and-retries trigger: "measure ... the p99.9 gap between first attempt and last retry, and keep twice that
gap".  How many duplicate effects does a key window of W seconds let through when clients retry with backoff through outages of
different tail shapes?  Stdlib only, deterministic (seeded random.Random).

usage: idempotency_window_bench.py [--seed N] [--out FILE]
Model: only an AMBIGUOUS operation can duplicate: its first attempt committed its effect and the key, but the answer was lost, so the
client retries.  A retry arriving after the key expired (W seconds after the first attempt) applies the effect again: a duplicate.
The client retries with full jitter (sleep uniform(0, min(CAP_S, BASE_S * 2^k))) until an attempt succeeds or DEADLINE_S passes
(then it gives up and no duplicate happens).  An attempt succeeds when the dependency is up and a transient failure (share P_FAIL)
does not hit it.  With share Q_OUT of the ambiguous operations the dependency is down for a residual time R after the first attempt;
R is drawn from one of three tail shapes with the SAME median (20 s): exponential, lognormal (sigma 2) and Pareto (alpha 1.2).
Per shape: the gap G = time from the first attempt to the successful retry (a client that gave up counts as the deadline, for the percentile
only), its p99.9, and the share of ambiguous operations that duplicate at each window W: fixed ones (300 s broker window, 24 h key)
and multiples of the p99.9 gap (1, 2, 3, 5, 10 x).  Writes FILE (default results/idempotency-window.txt next to this script):
`key = value` lines, then a table.  See README for what does not transfer."""
import math, os, random, sys

N = 1_000_000                                  # ambiguous operations per shape per replicate
REPS = 3
BASE_S, CAP_S, DEADLINE_S = 1.0, 60.0, 7 * 86400.0
P_FAIL, Q_OUT, MEDIAN_S = 0.10, 0.05, 20.0
MULTS = (1, 2, 3, 5, 10)
FIXED_W = (("300s", 300.0), ("24h", 86400.0))
SHAPES = ("exponential", "lognormal", "pareto")
TOL = 1e-4                                      # duplicate share of ambiguous operations the tolerance row asks for


def residual(shape, rnd):
    if shape == "exponential":
        return rnd.expovariate(math.log(2) / MEDIAN_S)
    if shape == "lognormal":
        return rnd.lognormvariate(math.log(MEDIAN_S), 2.0)
    a = 1.2
    return MEDIAN_S / 2 ** (1 / a) / (1.0 - rnd.random()) ** (1 / a)       # Pareto, minimum MEDIAN / 2^(1/a)


def gaps(shape, seed, n=N):
    """Gap to the successful retry for n ambiguous operations; DEADLINE_S marks a client that gave up."""
    rnd = random.Random(seed)
    rand, uni = rnd.random, rnd.uniform
    out = []
    for _ in range(n):
        down = residual(shape, rnd) if rand() < Q_OUT else 0.0
        t, k = 0.0, 0
        while True:
            t += uni(0.0, min(CAP_S, BASE_S * 2 ** k)) if k < 7 else uni(0.0, CAP_S)
            k += 1
            if t >= DEADLINE_S:
                t = DEADLINE_S
                break
            if t >= down and rand() >= P_FAIL:
                break
        out.append(t)
    out.sort()
    return out


def share_over(g, w):
    """Share of operations whose successful retry came after w (a client that gave up, at DEADLINE_S, never duplicates)."""
    lo, hi = 0, len(g)
    while lo < hi:
        m = (lo + hi) // 2
        if g[m] > w:
            hi = m
        else:
            lo = m + 1
    over = len(g) - lo
    gave = len(g) - _bisect_left(g, DEADLINE_S)
    return (over - gave) / len(g)


def _bisect_left(g, x):
    lo, hi = 0, len(g)
    while lo < hi:
        m = (lo + hi) // 2
        if g[m] < x:
            lo = m + 1
        else:
            hi = m
    return lo


def main(argv):
    seed, out, a = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "idempotency-window.txt"), list(argv)
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: idempotency_window_bench.py [--seed N] [--out FILE]")
    kv, rows, ppm2 = [("seed", seed), ("ambiguous_operations_per_shape_replicate", N), ("replicates", REPS),
                      ("transient_failure_share", P_FAIL), ("outage_share_of_ambiguous", Q_OUT),
                      ("backoff", "full jitter base %gs cap %gs deadline %gh" % (BASE_S, CAP_S, DEADLINE_S / 3600))], [], {}
    for shape in SHAPES:
        reps = [gaps(shape, seed + 100 * i) for i in range(REPS)]
        mean = lambda f: sum(f(g) for g in reps) / REPS
        g999 = mean(lambda g: g[int(0.999 * len(g))])
        kv.append(("%s_p99_9_gap_s" % shape, round(g999, 1)))
        kv.append(("%s_giveup_share" % shape, round(mean(lambda g: (len(g) - _bisect_left(g, DEADLINE_S)) / len(g)), 6)))
        for name, w in FIXED_W:
            s = mean(lambda g: share_over(g, w))
            kv.append(("%s_dup_share_ppm_at_%s" % (shape, name), round(s * 1e6)))
            rows.append((shape, name, w, s * 1e6))
        for m in MULTS:
            s = mean(lambda g: share_over(g, m * g999))
            kv.append(("%s_dup_share_ppm_at_%dx_p99_9_gap" % (shape, m), round(s * 1e6)))
            rows.append((shape, "%dx" % m, m * g999, s * 1e6))
            if m == 2:
                ppm2[shape] = round(s * 1e6)
        need = next((m for m in (1, 2, 3, 5, 10, 20, 50, 100, 200, 500, 1000)
                     if mean(lambda g: share_over(g, m * g999)) <= TOL), None)
        kv.append(("%s_min_multiple_of_p99_9_gap_for_dup_share_under_100ppm" % shape, need if need else "none_up_to_1000"))
    kv.append(("max_dup_share_ppm_at_2x_p99_9_gap", max(ppm2.values())))
    kv.append(("min_dup_share_ppm_at_2x_p99_9_gap", min(ppm2.values())))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# shape        window   window_s     duplicates_per_million_ambiguous_operations\n")
        for r in rows:
            f.write("# %-12s %-8s %-12.1f %.1f\n" % r)
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
