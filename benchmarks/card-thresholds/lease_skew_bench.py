#!/usr/bin/env python3
"""Measure how many false failovers a leader lease sized as a multiple of the round-trip p99 suffers: the consensus-timeouts card's
"lengthen the lease when false failovers exceed 1 per week or timeouts sit under 5 times the p99 round trip" and "5 times the round trip
tail leaves slack for a pause".  Stdlib only, deterministic (seeded random.Random).

usage: lease_skew_bench.py [--seed N] [--out FILE]
Model (time in ms): the holder renews every R = T/3 (the 1/3-of-TTL rule); the granter extends the lease to receipt + T on each
renewal it gets; a FALSE FAILOVER is a gap between two renewals the granter receives that exceeds T while the holder is alive.  Three
disturbances, each counted per week at lease T = k x P for k in K_GRID and a round-trip p99 P of 1, 10 and 150 ms:
 1. network: one-way renewal delay lognormal (sigma 0.6) with p99 = P, each renewal lost with probability 1e-3, 2 000 000 cycles per k
    (scale-free, so run once per k); false failovers per cycle scaled to the cycles in a week.
 2. holder pause (stop-the-world, VM freeze): PAUSES_PER_WEEK = 1008 (6 per hour) pauses at a random phase of the renewal cycle; a pause
    of length L makes the gap L + phase + delay jitter.  Two lognormal profiles: A p50 5 ms / p99 200 ms, B p50 1 ms / p99 20 ms.
    400 000 sampled pauses per (P, profile), shared across k.
 3. granter clock step: STEPS_PER_WEEK = 7 forward steps of lognormal size (p50 5 ms, sigma 1.5, p99 about 164 ms) at a random age
    of the lease; a step J fails the lease when age + J > T.  A static offset between two clocks only matters to a lease stored as a
    timestamp: it shortens T by that offset (second table, offsets 0 / 5 / 50 ms).
Writes FILE (default results/lease-skew.txt next to this script): `key = value` lines, then tables.  See README for tolerance and
what does not transfer."""
import math, os, random, sys

PS = (1, 10, 150)
K_GRID = (2, 3, 5, 10, 20, 50, 100, 200, 500, 1000)
WEEK_MS = 7 * 86400 * 1000.0
PAUSES_PER_WEEK, STEPS_PER_WEEK = 1008, 7
NET_SIGMA, LOSS, NCYC = 0.6, 1e-3, 2000000
NPAUSE = 400000
PROFILES = {"A": (5.0, 200.0), "B": (1.0, 20.0)}             # (p50, p99) ms of a pause
STEP_P50, STEP_SIGMA = 5.0, 1.5
Z99 = 2.3263478740408408


def delay_sample(rnd, p99):
    mu = math.log(p99) - Z99 * NET_SIGMA
    return math.exp(rnd.gauss(mu, NET_SIGMA))


def network_rate(k, ds, losts):
    """false failovers per cycle for lease T = k x P with P = 1 (scale-free): returns (events, cycles)."""
    T = float(k)
    R = T / 3.0
    last, ev = 0.0, 0
    for i in range(len(ds)):
        if losts[i]:
            continue
        r = i * R + ds[i]
        if r > last:
            if r - last > T:
                ev += 1
            last = r
    return ev


def pause_samples(rnd, p99_rtt, prof):
    p50, p99 = PROFILES[prof]
    sg = math.log(p99 / p50) / Z99
    mu = math.log(p50)
    return [(math.exp(rnd.gauss(mu, sg)), rnd.random(), delay_sample(rnd, p99_rtt), delay_sample(rnd, p99_rtt)) for _ in range(NPAUSE)]


def pause_prob(samples, T, offset=0.0):
    R, lim, n = T / 3.0, T - offset, 0
    for L, u, d1, d2 in samples:
        gap = max(L + u * R, R) + d2 - d1
        if gap > lim:
            n += 1
    return n / len(samples)


def step_samples(rnd):
    return [(math.exp(rnd.gauss(math.log(STEP_P50), STEP_SIGMA)), rnd.random()) for _ in range(NPAUSE)]


def step_prob(samples, T):
    R, n = T / 3.0, 0
    for J, u in samples:
        if u * R + J > T:
            n += 1
    return n / len(samples)


def fmt(x):
    return "%.3g" % x


def main(argv):
    seed, out, a = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "lease-skew.txt"), list(argv)
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: lease_skew_bench.py [--seed N] [--out FILE]")
    kv = [("seed", seed), ("network_cycles_per_k", NCYC), ("pauses_sampled_per_cell", NPAUSE), ("pauses_per_week", PAUSES_PER_WEEK),
          ("clock_steps_per_week", STEPS_PER_WEEK)]
    rnd = random.Random(seed)
    ds = [delay_sample(rnd, 1.0) for _ in range(NCYC)]
    losts = [rnd.random() < LOSS for _ in range(NCYC)]
    net = {k: network_rate(k, ds, losts) / NCYC for k in K_GRID}       # false failovers per cycle
    steps = step_samples(random.Random(seed + 1))
    rows, minimal, minimal_net, k5 = [], {}, {}, {}
    for P in PS:
        for prof in sorted(PROFILES):
            ps = pause_samples(random.Random(seed * 31 + P * 7 + ord(prof)), P, prof)
            for k in K_GRID:
                T = k * P
                cycles_week = WEEK_MS / (T / 3.0)
                w_net = net[k] * cycles_week
                w_pause = pause_prob(ps, T) * PAUSES_PER_WEEK
                w_step = step_prob(steps, T) * STEPS_PER_WEEK
                tot = w_net + w_pause + w_step
                rows.append((P, prof, k, T, w_net, w_pause, w_step, tot))
                if w_pause + w_step <= 1.0 and (P, prof) not in minimal:
                    minimal[(P, prof)] = k
                if tot <= 1.0 and (P, prof) not in minimal_net:
                    minimal_net[(P, prof)] = k
                if k == 5:
                    k5[(P, prof)] = tot
    for P in PS:
        for prof in sorted(PROFILES):
            kv.append(("profile%s_p99_%dms_min_k_pause_and_step_le_1_per_week" % (prof, P), minimal.get((P, prof), "above_%d" % K_GRID[-1])))
            kv.append(("profile%s_p99_%dms_min_k_incl_network_le_1_per_week" % (prof, P), minimal_net.get((P, prof), "above_%d" % K_GRID[-1])))
            kv.append(("profile%s_p99_%dms_k5_false_failovers_per_week" % (prof, P), fmt(k5[(P, prof)])))
    for k in K_GRID:
        kv.append(("network_only_k%d_false_failovers_per_million_cycles" % k, fmt(net[k] * 1e6)))
    skew = []
    P, prof = 10, "A"
    ps = pause_samples(random.Random(seed * 31 + P * 7 + ord(prof)), P, prof)
    for off in (0.0, 5.0, 50.0):
        for k in (5, 20, 100):
            T = k * P
            skew.append((off, k, pause_prob(ps, T, off) * PAUSES_PER_WEEK))
            kv.append(("stored_timestamp_skew_%dms_profileA_p99_10ms_k%d_pause_false_failovers_per_week" % (off, k), fmt(skew[-1][2])))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for key, v in kv:
            f.write("%s = %s\n" % (key, v))
        f.write("\n# P_ms profile k lease_ms network/wk pause/wk step/wk total/wk   (false failovers per week)\n")
        for P, prof, k, T, wn, wp, ws, tot in rows:
            f.write("# %-4d %s %-5d %-8d %-10s %-10s %-10s %s\n" % (P, prof, k, T, fmt(wn), fmt(wp), fmt(ws), fmt(tot)))
        f.write("\n# stored-timestamp skew (offset shortens the lease): offset_ms k pause/wk  (profile A, P = 10 ms)\n")
        for off, k, w in skew:
            f.write("# %-5d %-4d %s\n" % (off, k, fmt(w)))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
