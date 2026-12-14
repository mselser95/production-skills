#!/usr/bin/env python3
"""Measure what the consumer-fetch-batching-and-inflight-cap card's batch rule buys and where it breaks: "pick the batch so that
batch size times p99 per-message time is at most half the ack deadline (deadline 60 s and p99 0.5 s give at most 60 messages)" and
"acknowledge per message".  Stdlib only, deterministic (seeded random.Random).

usage: batch_size_bench.py [--seed N] [--out FILE]
Model (seconds): one consumer, per-message handling time lognormal with a stated mean and p99 (assumed mean 0.1 s, p99 0.5 s), a
fixed cost F per fetch (assumed 0.05 s round trip), messages handled in sequence, the broker redelivers a batch not acknowledged
within the deadline (assumed 60 s, measured from the fetch).
 Part A (redelivery): a saturated consumer; batch time = F + s x (sum of B handling times), where s is a DOWNSTREAM SLOWDOWN that
   multiplies every handling time in the batch at once (s = 1 is the independent case).  Share of batches over the deadline for
   B in a grid and s in a grid; the headline is the largest s on the grid at which the card's B = 60 keeps that share at or below 1
   percent (the card's own redelivery trigger).
 Part B (tail latency): Poisson arrivals at a rate that is 0.9 of the B = 1 capacity, the consumer takes min(B, queued) messages per
   fetch; latency = ack time - arrival, acknowledged at the END of the batch (`batch ack`) or as each message finishes (`msg ack`).
   p99 latency against B; the B that minimises it.
Writes FILE (default results/batch-size.txt next to this script): `key = value` lines, then tables.  See README."""
import math, os, random, sys

MEAN, P99, F, DEADLINE = 0.1, 0.5, 0.05, 60.0
RHO = 0.9
NA = 6000          # part A batches per B
NB = 100000        # part B messages per cell
B_GRID_A = (1, 10, 30, 60, 100, 200, 400)
S_GRID = (1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20)
B_GRID_B = (1, 2, 4, 8, 16, 32, 64, 128)
SHARE_OK = 0.01
Z99 = 2.3263478740408408


def sigma_mu(mean, p99):
    k = math.log(p99 / mean)           # = Z sigma - sigma^2 / 2
    sig = Z99 - math.sqrt(Z99 * Z99 - 2 * k)
    return math.log(mean) - sig * sig / 2, sig


def fmt(x):
    if x is None:
        return "none"
    if isinstance(x, int):
        return str(x)
    return ("%.4f" % x).rstrip("0").rstrip(".") or "0"


def quant(sorted_xs, q):
    return sorted_xs[min(len(sorted_xs) - 1, int(q * len(sorted_xs)))]


def part_a(seed, mean, p99, f, deadline, nb=NA):
    mu, sig = sigma_mu(mean, p99)
    sums = {}
    for B in B_GRID_A:
        r = random.Random(seed * 1000003 + B)
        sums[B] = [sum(r.lognormvariate(mu, sig) for _ in range(B)) for _ in range(nb)]
    return sums


def over_share(sums_b, f, s, deadline):
    return sum(1 for x in sums_b if f + s * x > deadline) / len(sums_b)


def max_slowdown(sums_b, f, deadline):
    best = None
    for s in S_GRID:
        if over_share(sums_b, f, s, deadline) <= SHARE_OK:
            best = s
        else:
            break
    return best


def part_b(seed, mean, p99, f, rho, B, n=NB):
    mu, sig = sigma_mu(mean, p99)
    lam = rho / (mean + f)
    r = random.Random(seed * 7919 + 1)
    t, arr = 0.0, []
    for _ in range(n):
        t += r.expovariate(lam)
        arr.append(t)
    rs = random.Random(seed * 104729 + 2)
    svc = [rs.lognormvariate(mu, sig) for _ in range(n)]
    lat_b, lat_m = [], []
    t, i = 0.0, 0
    while i < n:
        if arr[i] > t:
            t = arr[i]
        j = i
        while j < n and j - i < B and arr[j] <= t:
            j += 1
        t += f
        fin = []
        for k in range(i, j):
            t += svc[k]
            fin.append(t)
        for k, tf in zip(range(i, j), fin):
            lat_b.append(t - arr[k])
            lat_m.append(tf - arr[k])
        i = j
    w = len(lat_b) // 10
    lb = sorted(lat_b[w:])
    lm = sorted(lat_m[w:])
    return quant(lb, 0.99), quant(lm, 0.99), quant(lb, 0.5)


def best_b(seed, mean, p99, f, rho):
    rows = [(B,) + part_b(seed, mean, p99, f, rho, B) for B in B_GRID_B]
    return rows, min(rows, key=lambda x: x[1])[0], min(rows, key=lambda x: x[2])[0]


def main(argv):
    seed, out = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "batch-size.txt")
    a = list(argv)
    while a:
        k = a.pop(0)
        if k == "--seed":
            seed = int(a.pop(0))
        elif k == "--out":
            out = a.pop(0)
        else:
            raise SystemExit(__doc__)
    kv, tA, tB, tS = [], [], [], []
    sums = part_a(seed, MEAN, P99, F, DEADLINE)
    head = max_slowdown(sums[60], F, DEADLINE)
    for B in B_GRID_A:
        xs = sorted(F + x for x in sums[B])
        row = [B, quant(xs, 0.5), quant(xs, 0.99), quant(xs, 0.999)] + [over_share(sums[B], F, s, DEADLINE) for s in (1, 3, 5, 8, 12)]
        tA.append(row)
        kv.append(("B%d_independent_batch_time_p99_s" % B, fmt(quant(xs, 0.99))))
        kv.append(("B%d_card_rule_B_x_p99_s" % B, fmt(B * P99)))
    for B in B_GRID_A:
        kv.append(("B%d_max_slowdown_x_over_deadline_share_le_1pct" % B, fmt(max_slowdown(sums[B], F, DEADLINE))))
    # the independent-case B that keeps the batch time p99 at half the deadline, from the sum's own scaling
    mu, sig = sigma_mu(MEAN, P99)
    kv.append(("lognormal_sigma_for_mean0p1_p99_0p5", fmt(sig)))
    rows, bp99, bp50 = best_b(seed, MEAN, P99, F, RHO)
    for B, lb, lm, med in rows:
        tB.append((B, lb, lm, med))
        kv.append(("rho0p9_B%d_batch_ack_p99_latency_s" % B, fmt(lb)))
        kv.append(("rho0p9_B%d_msg_ack_p99_latency_s" % B, fmt(lm)))
    kv.append(("rho0p9_B_minimising_batch_ack_p99_latency", fmt(bp99)))
    kv.append(("rho0p9_B_minimising_msg_ack_p99_latency", fmt(min(rows, key=lambda x: x[2])[0])))
    # sensitivity (each assumed parameter halved and doubled, headline = max slowdown at B = 60; part B = B minimising batch-ack p99)
    for name, val, kw in (("mean_s", 0.05, dict(mean=0.05)), ("mean_s", 0.2, dict(mean=0.2)),
                          ("p99_s", 0.25, dict(p99=0.25)), ("p99_s", 1.0, dict(p99=1.0)),
                          ("deadline_s", 30.0, dict(deadline=30.0)), ("deadline_s", 120.0, dict(deadline=120.0)),
                          ("fetch_cost_s", 0.025, dict(f=0.025)), ("fetch_cost_s", 0.1, dict(f=0.1))):
        p = dict(mean=MEAN, p99=P99, f=F, deadline=DEADLINE)
        p.update(kw)
        sm = part_a(seed, p["mean"], p["p99"], p["f"], p["deadline"], nb=3000)
        h = max_slowdown(sm[60], p["f"], p["deadline"])
        bb = best_b(seed, p["mean"], p["p99"], p["f"], RHO)[1]
        tS.append((name, val, h, bb))
        kv.append(("sens_%s_%g_max_slowdown_at_B60" % (name, val), fmt(h)))
        kv.append(("sens_%s_%g_B_minimising_batch_ack_p99" % (name, val), fmt(bb)))
    for rho in (0.45, 0.8, 0.95):
        bb = best_b(seed, MEAN, P99, F, rho)[1]
        tS.append(("rho", rho, None, bb))
        kv.append(("sens_rho_%g_B_minimising_batch_ack_p99" % rho, fmt(bb)))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as fh:
        fh.write("card_B60_max_slowdown_x_batch_time_over_deadline_le_1pct = %s\n" % fmt(head))
        fh.write("seed = %d\nbatches_per_B_part_A = %d\nmessages_per_cell_part_B = %d\n" % (seed, NA, NB))
        for k, v in kv:
            fh.write("%s = %s\n" % (k, v))
        fh.write("\n# table A: mean 0.1 s, p99 0.5 s, F 0.05 s, deadline 60 s. B p50 p99 p99.9 (s, independent) | share of batches over the deadline at slowdown 1 3 5 8 12\n")
        for r in tA:
            fh.write("# %-4d %-8s %-8s %-8s | %s\n" % (r[0], fmt(r[1]), fmt(r[2]), fmt(r[3]), " ".join("%-7s" % fmt(x) for x in r[4:])))
        fh.write("\n# table B: arrivals at 0.9 of the B=1 capacity. B batch-ack p99 latency s, msg-ack p99 latency s, batch-ack median s\n")
        for B, lb, lm, med in tB:
            fh.write("# %-4d %-9s %-9s %s\n" % (B, fmt(lb), fmt(lm), fmt(med)))
        fh.write("\n# table S (sensitivity): parameter value max_slowdown_at_B60 B_minimising_batch_ack_p99\n")
        for n_, v, h, bb in tS:
            fh.write("# %-12s %-6g %-6s %s\n" % (n_, v, fmt(h), fmt(bb)))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
