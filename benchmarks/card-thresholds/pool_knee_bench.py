#!/usr/bin/env python3
"""Measure where the wait knee sits for a pool of c servers: the queueing card's "cap utilisation at 70 percent and add capacity when
p99 queue wait exceeds the service time at 60 percent" and capacity-math's "wait in units of S at rho 0.5 .. 0.95: 1, 2.3, 4, 9, 19"
are one-lane (M/M/1) numbers.  Where is the knee for c = 1 / 10 / 50 / 100?  Stdlib only, deterministic (seeded random.Random).

usage: pool_knee_bench.py [--seed N] [--out FILE]
Model: open Poisson arrivals, c identical servers behind ONE FIFO queue, service time mean S = 1 (so every wait is in units of S).
Exponential service (M/M/c) over rho 0.30 .. 0.98 in steps of 0.02, 600 000 arrivals per cell, the first 10 percent dropped.  Per cell:
simulated mean wait, p99 wait and P(wait > 0), beside the exact Erlang C values (P(Wq > t) = C exp(-(c/S - lambda) t)).  A second
table runs lognormal service with Cs^2 = 4 (the same arrivals) at rho 0.5 .. 0.95 for c = 1 and 10 and reports the mean-wait ratio to
exponential against the (1 + Cs^2) / 2 = 2.5 the card quotes.  Writes FILE (default results/pool-knee.txt next to this script):
`key = value` lines, then tables.  See README for what does not transfer."""
import heapq, math, os, random, sys

CS = (1, 10, 50, 100)
RHOS = [round(0.30 + 0.02 * i, 2) for i in range(35)]          # 0.30 .. 0.98
N, WARM = 600000, 60000
GEN_RHOS, GEN_CS, CS2 = (0.5, 0.7, 0.8, 0.9, 0.95), (1, 10), 4.0
SIG2 = math.log(1.0 + CS2)                                       # lognormal with mean 1 and squared coefficient of variation CS2


def erlang_c(c, rho):
    a, term, s = rho * c, 1.0, 1.0
    for k in range(1, c):
        term *= a / k
        s += term
    t = term * a / c / (1.0 - rho)
    return t / (s + t)


def exact(c, rho):
    pc = erlang_c(c, rho)
    mean = pc / (c * (1.0 - rho))
    p99 = 0.0 if pc <= 0.01 else math.log(pc / 0.01) / (c * (1.0 - rho))
    return pc, mean, p99


def sim(c, rho, seed, lognormal=False):
    rnd = random.Random(seed)
    lam = rho * c
    free, t, waits, sg = [0.0] * c, 0.0, [], math.sqrt(SIG2)
    for i in range(N):
        t += rnd.expovariate(lam)
        s = math.exp(rnd.gauss(-SIG2 / 2.0, sg)) if lognormal else rnd.expovariate(1.0)
        f = free[0]
        w = f - t if f > t else 0.0
        heapq.heapreplace(free, t + w + s)
        if i >= WARM:
            waits.append(w)
    waits.sort()
    n = len(waits)
    return sum(waits) / n, waits[int(0.99 * n)], sum(1 for w in waits if w > 0.0) / n


def main(argv):
    seed, out, a = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "pool-knee.txt"), list(argv)
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: pool_knee_bench.py [--seed N] [--out FILE]")
    kv, rows, knee = [("seed", seed), ("arrivals_per_cell", N), ("service_mean", 1)], [], {}
    for c in CS:
        p99_ok = mean1_ok = mean2_ok = None
        for rho in RHOS:
            m, p99, pw = sim(c, rho, seed * 7919 + c)
            pc, em, ep99 = exact(c, rho)
            rows.append((c, rho, m, em, p99, ep99, pw, pc))
            if p99_ok is None and p99 > 1.0: p99_ok = round(rho - 0.02, 2)
            if mean1_ok is None and m > 1.0: mean1_ok = round(rho - 0.02, 2)
            if mean2_ok is None and m > 2.0: mean2_ok = round(rho - 0.02, 2)
            if rho in (0.5, 0.7, 0.8, 0.9, 0.94):
                kv.append(("c%d_rho%.2f_mean_wait_sim_exact" % (c, rho), "%.3f_%.3f" % (m, em)))
        kv.append(("c%d_max_rho_p99_wait_within_1S" % c, p99_ok if p99_ok is not None else "none_up_to_0.30"))
        kv.append(("c%d_max_rho_mean_wait_within_1S" % c, mean1_ok if mean1_ok is not None else "above_0.98"))
        kv.append(("c%d_max_rho_mean_wait_within_2S" % c, mean2_ok if mean2_ok is not None else "above_0.98"))
        knee[c] = p99_ok
    gen = []
    for c in GEN_CS:
        for rho in GEN_RHOS:
            m1, _, _ = sim(c, rho, seed * 7919 + c)
            m2, _, _ = sim(c, rho, seed * 7919 + c, True)
            r = m2 / m1
            gen.append((c, rho, m1, m2, r))
            kv.append(("c%d_rho%.2f_lognormal_cs2_4_over_exponential_mean_wait" % (c, rho), round(r, 2)))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# c  rho   mean_sim mean_exact  p99_sim p99_exact  P(wait>0)_sim P(wait>0)_exact\n")
        for c, rho, m, em, p99, ep99, pw, pc in rows:
            f.write("# %-3d %.2f  %-8.3f %-10.3f  %-7.3f %-9.3f  %-13.3f %.3f\n" % (c, rho, m, em, p99, ep99, pw, pc))
        f.write("\n# c  rho   mean_exp mean_lognormal_cs2_4  ratio  (card quotes (1+Cs^2)/2 = 2.5)\n")
        for c, rho, m1, m2, r in gen:
            f.write("# %-3d %.2f  %-8.3f %-20.3f  %.2f\n" % (c, rho, m1, m2, r))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
