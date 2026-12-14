#!/usr/bin/env python3
"""Measure what a queue bound and a queue-age threshold buy under overload and cost at normal load: the backpressure-and-overload
card's "bound every in-process queue by size and age, reject when full", its yaml (queue_max 200, shed when queue age above 200 ms,
against a 500 ms client timeout) and "start shedding when the average queue wait passes 20 ms against a 500 ms task timeout".
Stdlib only, deterministic (seeded random.Random).

usage: queue_bound_bench.py [--seed N] [--out FILE]
Model (time in units of the mean service time S = 1): c identical servers behind ONE FIFO queue, Poisson arrivals, exponential
service, a client that gives up D after it arrived (D = 50 S assumed, so a 10 ms service is a 500 ms timeout).  A request that
completes after D is wasted: it is not goodput.  Goodput share = requests served within D, per unit time, over the capacity c / S.
Policies (all on the same arrival and service streams, common random numbers):
 cap      reject on arrival when Q requests already wait; the server serves every accepted request, EXPIRED OR NOT (no deadline check).
          Q is written as f x (c D / S): f = 1 is a queue whose full wait is exactly D.
 age      no cap; a request that has waited more than A at the head of the queue is dropped instead of served (A = a x D).
 cap+age  both, with A = D: the "drop requests whose deadline has expired" bullet.
Tables: (1) overload at 1.5 x capacity, c = 10 (the knee); (2) the same knee with the overload factor 1.25 / 1.5 / 2.0 and D / S
25 / 50 / 100 (the assumptions' sensitivity row); (3) cost at normal load (rho 0.7, 0.8, 0.9) for c = 1, 10, 50: the share of
requests the bound or the age threshold rejects although the pool is under capacity.
Writes FILE (default results/queue-bound.txt next to this script): `key = value` lines, then tables.  See README."""
import heapq, os, random, sys
from collections import deque

C_MAIN, D_MAIN, OVER_MAIN = 10, 50.0, 1.5
N = 150000
WARM = 0.1
F_GRID = (0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.5, 2.0, 5.0)
A_GRID = (0.04, 0.1, 0.2, 0.4, 0.8)
THRESH = 0.95


def stream(seed, c, lam_total, n, cs2=1.0):
    r = random.Random(seed * 1000003 + c)
    t, arr, svc = 0.0, [], []
    for _ in range(n):
        t += r.expovariate(lam_total)
        arr.append(t)
        svc.append(r.expovariate(1.0) if cs2 == 1.0 else r.gammavariate(1.0 / cs2, cs2))
    return arr, svc


def run(arr, svc, c, D, q=None, age=None):
    """-> (goodput share of capacity, p99 latency of good, rejected share, wasted share of served)."""
    free = [0.0] * c
    starts = deque()
    n = len(arr)
    w0 = int(n * WARM)
    good = rej = served = late = 0
    wsum = 0.0
    lat = []
    heappushpop = heapq.heappushpop
    for i in range(n):
        t = arr[i]
        while starts and starts[0] <= t:
            starts.popleft()
        m = i >= w0
        if q is not None and len(starts) >= q:
            if m:
                rej += 1
            continue
        f0 = free[0]
        st = f0 if f0 > t else t
        starts.append(st)
        if age is not None and st - t > age:
            if m:
                rej += 1
            continue
        heappushpop(free, st + svc[i])
        if m:
            served += 1
            wsum += st - t
            l = st + svc[i] - t
            if l <= D:
                good += 1
                lat.append(l)
            else:
                late += 1
    span = arr[-1] - arr[w0]
    lat.sort()
    p99 = lat[int(len(lat) * 0.99)] if lat else float("nan")
    return good / (c * span), p99, rej / (n - w0), (late / served if served else 0.0), (wsum / served if served else 0.0)


def fmt(x):
    return "%.4g" % x


def knee(c, D, over, seed, series):  # noqa
    """largest f on F_GRID where cap-only goodput stays >= THRESH x the best cap-only goodput at this load."""
    arr, svc = series
    res = [(f, run(arr, svc, c, D, q=max(1, int(round(f * c * D))))) for f in F_GRID]
    best = max(r[0] for _, r in res)
    ok = [f for f, r in res if r[0] >= THRESH * best]
    return (max(ok) if ok else 0.0), best, res


def main(argv):
    seed = 20261212
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "queue-bound.txt")
    i = 0
    while i < len(argv):
        if argv[i] == "--seed":
            seed = int(argv[i + 1]); i += 2
        elif argv[i] == "--out":
            out = argv[i + 1]; i += 2
        else:
            raise SystemExit(__doc__)
    t4, t5 = [], []
    kv, t1, t2, t3 = [("seed", seed), ("arrivals_per_cell", N), ("goodput_ok_threshold_of_best", THRESH)], [], [], []

    # table 1: the main overload cell, c = 10, D = 50 S, 1.5 x capacity
    ser = stream(seed, C_MAIN, OVER_MAIN * C_MAIN, N)
    k_main, best, res = knee(C_MAIN, D_MAIN, OVER_MAIN, seed, ser)
    for f, r in res:
        t1.append(("cap", f, r))
    unb = run(ser[0], ser[1], C_MAIN, D_MAIN)
    t1.append(("cap", "inf", unb))
    for a in A_GRID:
        t1.append(("age", a, run(ser[0], ser[1], C_MAIN, D_MAIN, age=a * D_MAIN)))
    for f in (1.0, 5.0):
        t1.append(("cap+age f=%g" % f, "A=D", run(ser[0], ser[1], C_MAIN, D_MAIN, q=int(f * C_MAIN * D_MAIN), age=D_MAIN)))
    kv.append(("c10_D50_over1p5_max_f_cap_only_goodput_ge_95pct_of_best", fmt(k_main)))
    kv.append(("c10_D50_over1p5_cap_only_best_goodput_share", fmt(best)))
    byf = dict(res)
    kv.append(("c10_D50_over1p5_cap_only_f1_goodput_share", fmt(byf[1.0][0])))
    kv.append(("c10_D50_over1p5_cap_only_f1_wasted_share_of_served", fmt(byf[1.0][3])))
    kv.append(("c10_D50_over1p5_unbounded_goodput_share", fmt(unb[0])))
    for f in (1.0, 5.0):
        r = [x for x in t1 if x[0] == "cap+age f=%g" % f][0][2]
        kv.append(("c10_D50_over1p5_cap_f%g_plus_age_D_goodput_share" % f, fmt(r[0])))
    # the card's yaml: queue_max 200 at a 500 ms timeout, c = 10, S = 10 ms -> f = 200 / (10 x 50) = 0.4
    kv.append(("card_yaml_queue_max_200_equals_f_when_c10_S10ms_D500ms", fmt(200.0 / (C_MAIN * D_MAIN))))

    # table 2: sensitivity of the knee to the assumptions.  Cs2 is the service-time spread (1 = exponential), the assumption the
    # knee actually rests on; overload, D and c are scale parameters that Little's law removes.
    sens = [("cs2", 0.5, C_MAIN, D_MAIN, OVER_MAIN, 0.5), ("cs2", 2.0, C_MAIN, D_MAIN, OVER_MAIN, 2.0),
            ("cs2", 4.0, C_MAIN, D_MAIN, OVER_MAIN, 4.0), ("cs2", 0.25, C_MAIN, D_MAIN, OVER_MAIN, 0.25),
            ("over", 1.25, C_MAIN, D_MAIN, 1.25, 1.0), ("over", 3.0, C_MAIN, D_MAIN, 3.0, 1.0),
            ("D", D_MAIN / 2, C_MAIN, D_MAIN / 2, OVER_MAIN, 1.0), ("D", D_MAIN * 2, C_MAIN, D_MAIN * 2, OVER_MAIN, 1.0),
            ("c", 1.0, 1, D_MAIN, OVER_MAIN, 1.0), ("c", 50.0, 50, D_MAIN, OVER_MAIN, 1.0)]
    for name, val, c, D, over, cs2 in sens:
        s2 = stream(seed, c, over * c, N, cs2)
        k, b, rr = knee(c, D, over, seed, s2)
        t2.append((name, val, c, D, over, k, b))
        kv.append(("sens_%s_%g_max_f_cap_only_goodput_ge_95pct_of_best" % (name, val), fmt(k)))
    # a bound sized for the healthy service time (the card's queue_max 200 = f 0.4) when the service time rises by m
    q0 = int(round(0.4 * C_MAIN * D_MAIN))
    for m in (1.0, 1.5, 2.0, 3.0):
        r = run([x * m for x in ser[0]], [x * m for x in ser[1]], C_MAIN, D_MAIN, q=q0)
        t4.append(("cap", m, r))
        kv.append(("fixed_queue_max_f0p4_service_time_x%g_goodput_share" % m, fmt(r[0])))
        r = run([x * m for x in ser[0]], [x * m for x in ser[1]], C_MAIN, D_MAIN, age=0.4 * D_MAIN)
        t4.append(("age a=0.4", m, r))
        kv.append(("fixed_age_a0p4_service_time_x%g_goodput_share" % m, fmt(r[0])))
    # the card's yaml read literally on ONE lane: queue_max 200 with D = 50 S is f = 4
    s1 = stream(seed, 1, OVER_MAIN, N)
    r = run(s1[0], s1[1], 1, D_MAIN, q=200)
    kv.append(("c1_D50_over1p5_queue_max_200_is_f4_goodput_share", fmt(r[0])))
    r = run(s1[0], s1[1], 1, D_MAIN, age=0.4 * D_MAIN)
    kv.append(("c1_D50_over1p5_age_a0p4_goodput_share", fmt(r[0])))
    # mean-wait trigger: the utilisation at which the mean wait reaches 0.04 D (20 ms of 500 ms)
    for c in (1, 10, 50):
        hit = None
        for k in range(25, 50):
            rho = k * 0.02
            s5 = stream(seed, c, rho * c, N)
            r = run(s5[0], s5[1], c, D_MAIN)
            if r[4] >= 0.04 * D_MAIN and hit is None:
                hit = rho
                break
        t5.append((c, hit))
        kv.append(("mean_wait_reaches_0p04D_c%d_first_grid_rho" % c, fmt(hit) if hit else "above_0.98"))
    # table 3: cost at normal load
    for c in (1, 10, 50):
        for rho in (0.7, 0.8, 0.9):
            s3 = stream(seed, c, rho * c, N)
            row = [c, rho]
            for f in (0.1, 0.2, 0.5):
                r = run(s3[0], s3[1], c, D_MAIN, q=max(1, int(round(f * c * D_MAIN))))
                row.append(r[2])
                kv.append(("normal_c%d_rho%g_cap_f%g_rejected_share" % (c, rho, f), fmt(r[2])))
            for a in (0.04, 0.1, 0.4):
                r = run(s3[0], s3[1], c, D_MAIN, age=a * D_MAIN)
                row.append(r[2])
                kv.append(("normal_c%d_rho%g_age_a%g_dropped_share" % (c, rho, a), fmt(r[2])))
            t3.append(row)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        # the index statistic first
        f.write("c10_D50_over1p5_max_f_cap_only_goodput_ge_95pct_of_best = %s\n" % fmt(k_main))
        for key, v in kv:
            if not key.startswith("c10_D50_over1p5_max_f_cap_only_goodput"):
                f.write("%s = %s\n" % (key, v))
        f.write("\n# table 1: c=10, D=50 S, offered 1.5 x capacity: policy bound goodput_share p99_good_S rejected_share wasted_share_of_served\n")
        for pol, b, r in t1:
            f.write("# %-14s %-6s %-9s %-9s %-9s %s\n" % (pol, b, fmt(r[0]), fmt(r[1]), fmt(r[2]), fmt(r[3])))
        f.write("\n# table 2 (sensitivity): parameter value c D_S overload knee_f best_goodput\n")
        for name, val, c, D, over, k, b in t2:
            f.write("# %-5s %-6g %-3d %-5g %-5g %-5s %s\n" % (name, val, c, D, over, fmt(k), fmt(b)))
        f.write("\n# table 4: queue_max sized f=0.4 (cap) or age a=0.4 for the healthy service time, service time x m, still 1.5 x the new capacity (goodput share is of the HEALTHY capacity, so its ceiling is 1/m): policy m goodput_share p99_good rejected wasted\n")
        for pol, m, r in t4:
            f.write("# %-10s %-4g %-9s %-9s %-9s %s\n" % (pol, m, fmt(r[0]), fmt(r[1]), fmt(r[2]), fmt(r[3])))
        f.write("\n# table 5: c, first grid utilisation (step 0.02) at which the MEAN queue wait reaches 0.04 D (20 ms of 500 ms)\n")
        for c, h in t5:
            f.write("# %-3d %s\n" % (c, fmt(h) if h else "above_0.98"))
        f.write("\n# table 3 (normal load, D=50 S): c rho rejected_share cap f=0.1 0.2 0.5 | dropped_share age a=0.04 0.1 0.4\n")
        for row in t3:
            f.write("# %-3d %-4g " % (row[0], row[1]) + " ".join("%-9s" % fmt(x) for x in row[2:]) + "\n")
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
