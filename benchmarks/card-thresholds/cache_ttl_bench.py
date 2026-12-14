#!/usr/bin/env python3
"""Measure what the ttl-budget-and-jitter card's TTL rule buys: "TTL = staleness budget minus replica lag minus one typical refill time"
(60 - 5 - 1 = 54 s), and what an invalidation on write adds to it.  Stdlib only, deterministic (seeded random.Random).

usage: cache_ttl_bench.py [--seed N] [--out FILE]
Model (seconds): N keys read by Poisson processes whose rates follow Zipf(s) over the key rank (total R reads per second), each key
written by an independent Poisson process of rate w.  A miss starts ONE fill (reads that arrive while it is in flight wait for it and
count as misses, not as extra origin loads); the fill reads the origin as of (start - L) when it goes through a replica lagging by L,
the entry is usable r seconds after the start and lives TTL seconds from then (no renewal on a hit).  A read is STALE when a write
landed after the entry's snapshot and before the read; its staleness age is the time since the FIRST such write.
 Modes: ttl (expiry only); inv (a delete a random delay d after each write, a share q of deletes lost, fills still through the lagging
 replica); inv_primary (inv, fills from the primary: lag 0); inv_repeat (inv plus a second delete L + r after the write, the card's
 'repeat the delete after more than L seconds').  A delete removes an entry already usable at that moment, not one still in flight.
 Metrics over the last four hours of a five hour run: hit rate, stale-read share, max and p99 staleness age of a stale read, origin loads per
 second (fills) and deletes per second.  Analytic cross-check (ttl mode, L = r = 0): hit = sum p_k x l_k T / (1 + l_k T).
Writes FILE (default results/cache-ttl.txt next to this script): `key = value` lines, then tables.  See README."""
import bisect, math, os, random, sys

N, ZS, R, W = 2000, 1.0, 20.0, 1 / 300.0
L, REFILL, BUDGET = 5.0, 1.0, 60.0
DELAY_MEAN, LOSS = 0.5, 0.01
DUR, WARM = 18000.0, 3600.0
TTLS = (1, 5, 15, 30, 54, 60, 300, 900, 3600)
MODES = ("ttl", "inv", "inv_primary", "inv_repeat")
HIT_TARGET = 0.80


def fmt(x):
    if x is None:
        return "none"
    if isinstance(x, int):
        return str(x)
    return ("%.4f" % x).rstrip("0").rstrip(".") or "0"


def zipf_p(n, s):
    w = [1.0 / (k ** s) for k in range(1, n + 1)]
    t = sum(w)
    return [x / t for x in w]


def poisson_times(r, rate, dur):
    out, t = [], 0.0
    if rate <= 0:
        return out
    while True:
        t += r.expovariate(rate)
        if t >= dur:
            return out
        out.append(t)


def gen(seed, n, zs, rr, w, delay_mean, loss, lag, refill):
    """per key: reads, writes, first-delete times, second-delete times (None-free lists, lost ones omitted)"""
    p = zipf_p(n, zs)
    keys = []
    for k in range(n):
        r = random.Random(seed * 1000003 + k)
        reads = poisson_times(r, rr * p[k], DUR)
        ups = poisson_times(r, w, DUR)
        d1, d2 = [], []
        for u in ups:
            if r.random() >= loss:
                d1.append(u + r.expovariate(1.0 / delay_mean))
            if r.random() >= loss:
                d2.append(u + lag + refill + r.expovariate(1.0 / delay_mean))
        d1.sort()
        d2.sort()
        keys.append((reads, ups, d1, sorted(d1 + d2)))
    return keys, p


def run(keys, mode, ttl, lag, refill):
    fills = hits = n = stale = 0
    ages = []
    nd_total = 0
    flag = lag if mode in ("ttl", "inv", "inv_repeat") else 0.0
    for reads, ups, d1, d12 in keys:
        dels = [] if mode == "ttl" else (d12 if mode == "inv_repeat" else d1)
        di, nd = 0, len(dels)
        ready = exp = None
        snap = 0.0
        for t in reads:
            while di < nd and dels[di] <= t:
                dt = dels[di]
                di += 1
                if exp is not None and ready <= dt < exp:
                    exp = None
                if dt >= WARM:
                    nd_total += 1
            if exp is not None and t < exp:
                hit = t >= ready
            else:
                snap, ready, exp = t - flag, t + refill, t + refill + ttl
                hit = False
                if t >= WARM:
                    fills += 1
            if t < WARM:
                continue
            n += 1
            hits += hit
            m = bisect.bisect_right(ups, snap)
            if m < len(ups) and ups[m] <= t:
                stale += 1
                ages.append(t - ups[m])
        for dt in dels[di:]:
            if WARM <= dt < DUR:
                nd_total += 1
    ages.sort()
    h = float(DUR - WARM)
    return dict(n=n, hit=hits / n, stale=stale / n, maxage=(ages[-1] if ages else 0.0),
                p99=(ages[min(len(ages) - 1, int(0.99 * len(ages)))] if ages else 0.0), origin=fills / h, dels=nd_total / h)


def analytic(p, rr, w, ttl):
    hit = st = 0.0
    for pk in p:
        lam = rr * pk
        hit += pk * lam * ttl / (1 + lam * ttl)
        st += pk * lam * (ttl - (1 - math.exp(-w * ttl)) / w) / (1 + lam * ttl)
    return hit, st


def largest(rows, key, ok):
    best = None
    for t, r in rows:
        if ok(r[key]):
            best = t
    return best


def main(argv):
    seed, out = 20261214, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "cache-ttl.txt")
    a = list(argv)
    while a:
        k = a.pop(0)
        if k == "--seed":
            seed = int(a.pop(0))
        elif k == "--out":
            out = a.pop(0)
        else:
            raise SystemExit(__doc__)
    kv, tabs = [], {}
    keys, p = gen(seed, N, ZS, R, W, DELAY_MEAN, LOSS, L, REFILL)
    for mode in MODES:
        rows = [(t, run(keys, mode, t, L, REFILL)) for t in TTLS]
        tabs[mode] = rows
        for t, r in rows:
            for f in ("hit", "stale", "maxage", "p99", "origin", "dels"):
                kv.append(("%s_ttl%d_%s" % (mode, t, f), fmt(r[f])))
    # analytic cross-check with no lag and no refill time
    z0 = run(keys, "ttl", 60, 0.0, 0.0)
    ah, ast = analytic(p, R, W, 60)
    kv.append(("check_ttl60_noLag_sim_hit", fmt(z0["hit"])))
    kv.append(("check_ttl60_noLag_analytic_hit", fmt(ah)))
    kv.append(("check_ttl60_noLag_sim_stale", fmt(z0["stale"])))
    kv.append(("check_ttl60_noLag_analytic_stale", fmt(ast)))
    # headlines
    head = {}
    for mode in MODES:
        head[mode + "_largest_ttl_maxage_le_budget"] = largest(tabs[mode], "maxage", lambda x: x <= BUDGET)
        head[mode + "_largest_ttl_p99age_le_5s"] = largest(tabs[mode], "p99", lambda x: x <= 5.0)
        head[mode + "_smallest_ttl_hit_ge_target"] = next((t for t, r in tabs[mode] if r["hit"] >= HIT_TARGET), None)
    for k, v in head.items():
        kv.append((k, fmt(v)))
    for mode in MODES:
        t = head[mode + "_smallest_ttl_hit_ge_target"]
        r = dict(tabs[mode])[t] if t is not None else None
        kv.append((mode + "_at_smallest_ttl_hit_ge_target_stale", fmt(r["stale"] if r else None)))
        kv.append((mode + "_at_smallest_ttl_hit_ge_target_origin_loads_per_s", fmt(r["origin"] if r else None)))
    headline = fmt(dict(tabs["ttl"])[54]["hit"])
    # sensitivity: each assumed parameter halved and doubled
    sens = []
    for name, val, kw in (("zipf_s", 0.5, dict(zs=0.5)), ("zipf_s", 2.0, dict(zs=2.0)),
                          ("write_rate_per_key_s", W / 2, dict(w=W / 2)), ("write_rate_per_key_s", W * 2, dict(w=W * 2)),
                          ("read_rate_s", R / 2, dict(rr=R / 2)), ("read_rate_s", R * 2, dict(rr=R * 2)),
                          ("replica_lag_s", L / 2, dict(lag=L / 2)), ("replica_lag_s", L * 2, dict(lag=L * 2)),
                          ("delete_loss", LOSS / 2, dict(loss=LOSS / 2)), ("delete_loss", LOSS * 2, dict(loss=LOSS * 2))):
        q = dict(n=N, zs=ZS, rr=R, w=W, delay_mean=DELAY_MEAN, loss=LOSS, lag=L, refill=REFILL)
        q.update(kw)
        ks, _ = gen(seed, q["n"], q["zs"], q["rr"], q["w"], q["delay_mean"], q["loss"], q["lag"], q["refill"])
        res = {m: run(ks, m, 54, q["lag"], q["refill"]) for m in ("ttl", "inv", "inv_repeat", "inv_primary")}
        need = {}
        for mode in ("ttl", "inv_primary"):
            need[mode] = next((t for t in (54, 300, 900, 3600) if run(ks, mode, t, q["lag"], q["refill"])["hit"] >= HIT_TARGET), None)
        res["need"] = need
        sens.append((name, val, res))
        for mode in ("ttl", "inv", "inv_repeat", "inv_primary"):
            kv.append(("sens_%s_%g_%s_ttl54_hit" % (name, val, mode), fmt(res[mode]["hit"])))
            kv.append(("sens_%s_%g_%s_ttl54_stale" % (name, val, mode), fmt(res[mode]["stale"])))
            kv.append(("sens_%s_%g_%s_ttl54_maxage" % (name, val, mode), fmt(res[mode]["maxage"])))
        for mode in ("ttl", "inv_primary"):
            kv.append(("sens_%s_%g_%s_smallest_ttl_hit_ge_target" % (name, val, mode), fmt(need[mode])))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as fh:
        fh.write("expiry_only_hit_rate_at_card_ttl54_budget60_lag5_refill1 = %s\n" % headline)
        fh.write("seed = %d\nkeys = %d\nzipf_s = %g\nreads_per_s = %g\nwrites_per_key_per_s = %s\nreplica_lag_s = %g\nrefill_s = %g\n" % (seed, N, ZS, R, fmt(W), L, REFILL))
        for k, v in kv:
            fh.write("%s = %s\n" % (k, v))
        for mode in MODES:
            fh.write("\n# table %s: TTL hit stale max_age_s p99_age_s origin_loads_per_s deletes_per_s\n" % mode)
            for t, r in tabs[mode]:
                fh.write("# %-5d %-7s %-8s %-8s %-8s %-8s %s\n" % (t, fmt(r["hit"]), fmt(r["stale"]), fmt(r["maxage"]), fmt(r["p99"]), fmt(r["origin"]), fmt(r["dels"])))
        fh.write("\n# table S (sensitivity, TTL 54 s): parameter value | ttl hit stale maxage | inv stale | inv_repeat stale | inv_primary stale | smallest TTL (of 54 300 900 3600) with hit >= 0.8: ttl, inv_primary\n")
        for name, val, res in sens:
            fh.write("# %-22s %-8g | %s %s %s | %s | %s | %s | %s %s\n" % (name, val, fmt(res["ttl"]["hit"]), fmt(res["ttl"]["stale"]), fmt(res["ttl"]["maxage"]),
                     fmt(res["inv"]["stale"]), fmt(res["inv_repeat"]["stale"]), fmt(res["inv_primary"]["stale"]), fmt(res["need"]["ttl"]), fmt(res["need"]["inv_primary"])))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
