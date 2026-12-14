#!/usr/bin/env python3
"""Measure the tail-latency-and-fanout hedging trigger: "hedge only after the p95 latency and cap hedges at about 5 percent extra
load".  What does a p95 hedge cost and buy as the pool's utilisation rises?  Stdlib only, deterministic (seeded random.Random).

usage: hedge_load_bench.py [--seed N] [--out FILE]
Model: one FIFO pool of C servers (M/G/c), Poisson arrivals at a baseline utilisation RHO, service time = lognormal body (median
10 ms, sigma 0.5) times 20 on 2 percent of attempts (independent straggler per attempt).  A hedge is a second attempt on the same
pool sent when the first has not finished after a delay D; the first attempt to finish answers.  Delay D is one of: `idle` = the
p95 of the service time (what a p95 measured on a quiet system gives; one constant), `loaded` = the p95 of the unhedged latency
at that same RHO (what the card says, remeasured at each load).  Cancel policy: `none` = the losing attempt runs to completion,
`queue` = a loser still waiting in the queue is dropped but one in service finishes.  Per RHO: unhedged p50/p95/p99 and, per
(delay, cancel), share of requests hedged, extra server busy time against unhedged, p99 and p99 change.  Writes FILE (default
results/hedge-load.txt next to this script): `key = value` lines, then a table.  See README for what does not transfer."""
import heapq, math, os, random, sys
from collections import deque

C, REQS, WARM = 10, 60000, 5000                  # servers, requests per run, requests dropped from the stats at the start
MED, SIGMA, SLOW_P, SLOW_X = 10.0, 0.5, 0.02, 20.0   # ms; lognormal body, straggler share, straggler slow-down
REPS, REP_RHOS, EXTRA_CAP = 8, (0.3, 0.4, 0.45, 0.5, 0.6), 0.10   # replicate seeds for the no-cancel stability grid, its RHOs, "stable" bound
RHOS = (0.3, 0.4, 0.45, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9)
MEAN_S = MED * math.exp(SIGMA * SIGMA / 2) * (1 - SLOW_P + SLOW_P * SLOW_X)


def svc(rnd):
    s = MED * math.exp(rnd.gauss(0.0, SIGMA))
    return s * SLOW_X if rnd.random() < SLOW_P else s


def pct(xs, q):
    return xs[min(len(xs) - 1, int(q * len(xs)))]


def run(seed, rho, delay, cancel):
    """delay None = unhedged.  Returns sorted latencies after warm-up, hedged share, busy ms."""
    rnd = random.Random(seed)
    lam = rho * C / MEAN_S                        # arrivals per ms
    ev, seq = [], 0                               # (time, seq, kind, a, b)   kind 0 arrival, 1 hedge, 2 done
    arr = []                                      # request arrival times
    done = []                                     # request finish time or None
    att = []                                      # attempt: [req, state(0 queued,1 running,2 finished,3 dropped), service, server]
    q, free, busy, hedged = deque(), list(range(C)), 0.0, 0
    running = [None] * C
    t_arr = rnd.expovariate(lam)
    heapq.heappush(ev, (t_arr, 0, 0, 0, 0))
    seq = 1
    nreq = 0

    def start(now):
        nonlocal busy, seq
        while free and q:
            a = q.popleft()
            if att[a][1] == 3:
                continue
            s = free.pop()
            att[a][1], att[a][3] = 1, s
            running[s] = a
            busy += att[a][2]
            heapq.heappush(ev, (now + att[a][2], seq, 2, a, 0)); seq += 1

    def new_attempt(r, now):
        att.append([r, 0, svc(rnd), -1])
        q.append(len(att) - 1)
        start(now)

    sibling = {}
    while ev:
        now, _, kind, a, _b = heapq.heappop(ev)
        if kind == 0:
            r = len(arr); arr.append(now); done.append(None); nreq += 1
            new_attempt(r, now)
            if delay is not None:
                heapq.heappush(ev, (now + delay, seq, 1, r, 0)); seq += 1
            if nreq < REQS:
                heapq.heappush(ev, (now + rnd.expovariate(lam), seq, 0, 0, 0)); seq += 1
        elif kind == 1:
            if done[a] is None:
                hedged += 1
                new_attempt(a, now)
                sibling[a] = len(att) - 1
        else:
            if att[a][1] != 1:
                continue
            att[a][1] = 2
            free.append(att[a][3]); running[att[a][3]] = None
            r = att[a][0]
            if done[r] is None:
                done[r] = now
                if cancel == "queue" and r in sibling:
                    o = sibling[r]
                    if o != a and att[o][1] == 0:
                        att[o][1] = 3
            start(now)
    lat = sorted(done[i] - arr[i] for i in range(WARM, len(arr)))
    return lat, hedged / len(arr), busy


def main(argv):
    seed, out = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "hedge-load.txt")
    a = argv[:]
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: hedge_load_bench.py [--seed N] [--out FILE]")
    rnd = random.Random(seed ^ 0x5eed)
    idle = pct(sorted(svc(rnd) for _ in range(200000)), 0.95)
    kv, rows = [("seed", seed), ("servers", C), ("requests_per_run", REQS), ("idle_p95_service_ms", round(idle, 2))], []
    res = {}
    for rho in RHOS:
        base, _, bbusy = run(seed, rho, None, "none")
        b50, b95, b99 = pct(base, .5), pct(base, .95), pct(base, .99)
        rows.append((rho, "none", "none", 0.0, 0.0, b50, b95, b99, 0.0))
        for dname, d in (("idle", idle), ("loaded", b95)):
            for cancel in ("none", "queue"):
                lat, hs, busy = run(seed, rho, d, cancel)
                p99 = pct(lat, .99)
                res[(rho, dname, cancel)] = (hs, busy / bbusy - 1, p99 / b99 - 1)
                rows.append((rho, dname, cancel, hs, busy / bbusy - 1, pct(lat, .5), pct(lat, .95), p99, p99 / b99 - 1))
    for rho in RHOS:
        k = "rho%g" % rho
        for dname in ("idle", "loaded"):
            hs, ex, ch = res[(rho, dname, "none")]
            kv.append(("%s_hedge_after_%s_p95_hedged_share" % (k, dname), round(hs, 4)))
            kv.append(("%s_hedge_after_%s_p95_extra_load" % (k, dname), round(ex, 4)))
            kv.append(("%s_hedge_after_%s_p95_p99_change" % (k, dname), round(ch, 4)))
    # no-cancel hedging tips into a feedback loop at a seed-dependent load: replicate seeds, count the runs with extra load over the cap
    rep = []
    for rho in REP_RHOS:
        base_busy = [run(seed + 1000 + i, rho, None, "none")[2] for i in range(REPS)]
        bad = sum(run(seed + 1000 + i, rho, idle, "none")[2] / base_busy[i] - 1 > EXTRA_CAP for i in range(REPS))
        rep.append((rho, bad))
    safe = 0.0
    for rho, bad in rep:
        if bad:
            break
        safe = rho
    kv.append(("no_cancel_max_rho_with_no_replicate_over_10pct_extra_load", safe))
    ok = [rho for rho in RHOS if res[(rho, "loaded", "queue")][2] <= -0.5]
    kv.append(("queue_cancel_max_rho_p95_hedge_cuts_p99_by_half", max(r for r in ok if all(x in ok for x in RHOS if x <= r))))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# rho  delay  cancel  hedged_share  extra_busy  p50_ms  p95_ms  p99_ms  p99_change_vs_unhedged\n")
        for r in rows:
            f.write("# %-4g %-6s %-6s %-6.4f %-7.4f %-7.2f %-7.2f %-8.2f %+.4f\n" % r)
        f.write("\n# no-cancel, idle-p95 delay, %d replicate seeds: rho  runs_with_extra_load_over_%g\n" % (REPS, EXTRA_CAP))
        for rho, bad in rep:
            f.write("# %-4g %d\n" % (rho, bad))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
