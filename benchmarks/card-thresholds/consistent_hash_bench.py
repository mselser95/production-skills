#!/usr/bin/env python3
"""Measure the partitioning-and-rebalancing card: "use consistent hashing so a membership change moves only a small share of keys" and
"rebalance when a node's request load deviates by more than 15% from the fleet average".  How many virtual nodes (tokens) per node does
a random-token ring need before no node is more than 15% off the mean, and how much does adding a node move?  Stdlib only,
deterministic (seeded random.Random).

usage: consistent_hash_bench.py [--seed N] [--out FILE]
Model: a ring of N nodes, V uniform random tokens each on [0, 1); a key belongs to the first token at or after its hash, so a token
owns the arc back to the previous token and a node owns the sum of its arcs.  Key hashes are uniform, so the share of keys a node holds
IS its arc total (exact, no key sampling).  Per cell (N, V): REPS independent rings; the deviation of a ring is max over nodes of
|share * N - 1| (0.15 = the card's out-of-balance line); we report its mean, its p95 over rings, and the share of rings within 15%.
Adding node N+1 (same tokens for the old nodes) moves exactly the new node's share, ideal 1/(N+1); we report the mean and the worst
ring's moved share over the ideal.  Comparison row: P equal fixed partitions dealt round-robin (the Dynamo S3 layout), whose deviation
is arithmetic: the most-loaded node holds ceil(P/N) partitions.  Writes FILE (default results/consistent-hash.txt next to this
script): `key = value` lines, then a table.  See README for what does not transfer."""
import math, os, random, sys

NS = (10, 100)
VS = (1, 4, 16, 64, 128, 256, 512, 1024)
REPS = {10: 400, 100: 60}
LINE = 0.15
FIXED_P = (64, 100, 128, 1000, 1024)


def shares(points, n):
    """points: sorted list of (token, node).  Returns each node's arc total (a token owns the arc back to the previous one)."""
    out = [0.0] * n
    prev = points[-1][0] - 1.0
    for t, node in points:
        out[node] += t - prev
        prev = t
    return out


def ring(n, v, rnd):
    """Tokens of n+1 nodes (the last is the node that joins) and the sorted ring with and without it."""
    pts = [(rnd.random(), node) for node in range(n + 1) for _ in range(v)]
    pts.sort()
    return shares([p for p in pts if p[1] < n], n), shares(pts, n + 1)


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def cell(n, v, seed):
    rnd = random.Random(seed * 1000003 + n * 4099 + v)
    devs, moved, over = [], [], []
    for _ in range(REPS[n]):
        before, after = ring(n, v, rnd)
        devs.append(max(abs(s * n - 1.0) for s in before))
        moved.append(after[n] * (n + 1))                       # moved share over the ideal 1/(n+1)
        over.append(max(before) * n - 1.0)
    return {"dev_mean": sum(devs) / len(devs), "dev_p95": pct(devs, 0.95), "within": sum(d <= LINE for d in devs) / len(devs),
            "moved_mean": sum(moved) / len(moved), "moved_max": max(moved), "over_mean": sum(over) / len(over)}


def fixed(n, p):
    return math.ceil(p / n) * n / p - 1.0                      # most-loaded node over the mean, partitions equal-size


def main(argv):
    seed, out, a = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "consistent-hash.txt"), list(argv)
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: consistent_hash_bench.py [--seed N] [--out FILE]")
    kv, rows = [("seed", seed), ("reps_10_nodes", REPS[10]), ("reps_100_nodes", REPS[100]), ("out_of_balance_line", LINE)], []
    need = {}
    for n in NS:
        for v in VS:
            c = cell(n, v, seed)
            rows.append((n, v, c))
            kv.append(("n%d_v%d_dev_mean_pct" % (n, v), round(100 * c["dev_mean"], 1)))
            kv.append(("n%d_v%d_within_15pct_share" % (n, v), round(c["within"], 3)))
            kv.append(("n%d_v%d_moved_over_ideal_mean" % (n, v), round(c["moved_mean"], 2)))
            if c["within"] >= 0.95 and n not in need:
                need[n] = v
        kv.append(("n%d_min_vnodes_for_95pct_of_rings_within_15pct" % n, need.get(n, "none_up_to_%d" % VS[-1])))
    for n in NS:
        for p in FIXED_P:
            kv.append(("n%d_fixed_%d_partitions_max_over_mean_pct" % (n, p), round(100 * fixed(n, p), 1)))
    kv.append(("min_vnodes_at_10_nodes_for_95pct_within_15pct", need.get(10, "none")))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# nodes vnodes  dev_mean_pct dev_p95_pct within15  moved_over_ideal_mean moved_over_ideal_max\n")
        for n, v, c in rows:
            f.write("# %-5d %-6d %-12.1f %-10.1f %-8.3f %-21.2f %.2f\n" % (n, v, 100 * c["dev_mean"], 100 * c["dev_p95"], c["within"],
                                                                         c["moved_mean"], c["moved_max"]))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
