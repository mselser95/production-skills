#!/usr/bin/env python3
"""Measure the retry-layering-and-schedule-across-call-chain trigger: "at most 3 attempts and a budget of 10 percent extra load"
and "a failing dependency sees 1.1x its normal load rather than 3x".  What do retries do to a dependency during a partial outage,
and does the system recover when the outage ends?  Stdlib only, deterministic (seeded random.Random).

usage: retry_storm_bench.py [--seed N] [--out FILE]
Model: one FIFO pool of C servers, Poisson first requests at a baseline utilisation RHO0, exponential service (mean 10 ms).  For
OUT_S seconds the service is slowed so the pool's capacity is CAP of normal (a partial outage; service time = draw / CAP, taken
when service starts).  The client gives each attempt TIMEOUT_MS to answer, then abandons it and retries up to 3 attempts in all.
Retry policy: `none` (retry at once), `expo` (wait 100 ms, 200 ms), `jitter` (wait uniform(0, 100 ms) then uniform(0, 200 ms), the
card's full jitter), each with or without a budget (token bucket: a first attempt adds 0.1 token, a retry costs one, at most 10
tokens), and `single` (one attempt, no retries).  Server mode: `serve` = an abandoned attempt still runs to completion (the
default), `shed` = an abandoned attempt still queued is dropped (deadline propagation).  Phases by the request's first-attempt
time: before (PRE_S), outage (OUT_S), after (POST_S).  Per cell: attempts reaching the pool per first request (load amplification)
in the outage and in the after phase, share of requests answered in time in each, and the seconds after the outage until every
later second answers at least 95 percent (None = never within the run).  Cells are the mean of REPS seeds.  Writes FILE (default
results/retry-storm.txt next to this script): `key = value` lines, then a table.  See README for what does not transfer."""
import heapq, os, random, sys
from collections import deque

C, MEAN_MS, TIMEOUT_MS, MAXTRY = 10, 10.0, 200.0, 3
PRE_S, OUT_S, POST_S = 5.0, 10.0, 25.0
REPS, RHO0S, CAPS = 3, (0.6, 0.8), (0.9, 0.7, 0.5)
BASE_MS, TOK_PER_REQ, TOK_MAX, OK_SHARE = 100.0, 0.1, 10.0, 0.95
POLICIES = (("single", 1, "none", False), ("none", 3, "none", False), ("expo", 3, "expo", False), ("jitter", 3, "jitter", False),
            ("none+budget", 3, "none", True), ("jitter+budget", 3, "jitter", True))


def run(seed, rho0, cap, maxtry, backoff, budget, shed):
    rnd = random.Random(seed)
    lam = rho0 * C / MEAN_MS                       # first requests per ms
    t_out0, t_out1, t_end = PRE_S * 1000, (PRE_S + OUT_S) * 1000, (PRE_S + OUT_S + POST_S) * 1000
    ev, seq = [], 0                                # (time, seq, kind, a): kind 0 request, 1 send attempt, 2 done, 3 timeout
    req = []                                       # [first_time, tries, resolved, ok]
    att = []                                       # [req, state(0 queued,1 running,2 done in time,3 abandoned)]
    q, free, tokens = deque(), C, TOK_MAX
    sent = [0, 0, 0]                               # attempts reaching the pool by phase of their request's first attempt
    wasted = 0

    def push(t, kind, a):
        nonlocal seq
        heapq.heappush(ev, (t, seq, kind, a)); seq += 1

    def phase(t):
        return 0 if t < t_out0 else 1 if t < t_out1 else 2

    def start(now):
        nonlocal free
        while free and q:
            a = q.popleft()
            if att[a][1] == 3 and shed:
                continue
            free -= 1
            s = rnd.expovariate(1.0 / MEAN_MS) / (cap if t_out0 <= now < t_out1 else 1.0)
            push(now + s, 2, a)

    push(rnd.expovariate(lam), 0, 0)
    while ev:
        now, _, kind, a = heapq.heappop(ev)
        if kind == 0:
            if now < t_end - 2 * TIMEOUT_MS * MAXTRY - 1000:
                push(now + rnd.expovariate(lam), 0, 0)
            req.append([now, 0, False, False])
            tokens = min(TOK_MAX, tokens + TOK_PER_REQ)
            push(now, 1, len(req) - 1)
        elif kind == 1:
            r = req[a]
            r[1] += 1
            sent[phase(r[0])] += 1
            att.append([a, 0]); k = len(att) - 1
            q.append(k); push(now + TIMEOUT_MS, 3, k)
            start(now)
        elif kind == 2:
            free += 1
            k = a
            if att[k][1] == 3:
                wasted += 1
            else:
                att[k][1] = 2
                r = req[att[k][0]]
                r[2], r[3] = True, True
            start(now)
        else:                                      # timeout of attempt a
            k = a
            if att[k][1] == 2:
                continue
            att[k][1] = 3
            r = req[att[k][0]]
            if r[2]:
                continue
            if r[1] >= maxtry:
                r[2] = True
                continue
            if budget:
                if tokens < 1.0:
                    r[2] = True
                    continue
                tokens -= 1.0
            ceil = BASE_MS * 2 ** (r[1] - 1)
            wait = 0.0 if backoff == "none" else ceil if backoff == "expo" else rnd.uniform(0.0, ceil)
            push(now + wait, 1, att[k][0])
    # per-phase stats over requests whose first attempt is before t_end - 1 s (every request has resolved by then)
    n, okc = [0, 0, 0], [0, 0, 0]
    bins = {}
    for first, _, _, ok in req:
        p = phase(first)
        n[p] += 1; okc[p] += ok
        if p == 2:
            b = int((first - t_out1) / 1000)
            x = bins.setdefault(b, [0, 0]); x[0] += 1; x[1] += ok
    rec = None
    for b in sorted(bins, reverse=True):
        if bins[b][1] / bins[b][0] < OK_SHARE:
            break
        rec = b
    last = max(bins)
    if rec is not None and rec == last and bins[last][1] / bins[last][0] < OK_SHARE:
        rec = None
    if rec is not None and not all(bins[b][1] / bins[b][0] >= OK_SHARE for b in bins if b >= rec):
        rec = None
    return {"amp_out": sent[1] / n[1], "amp_post": sent[2] / n[2], "ok_out": okc[1] / n[1], "ok_post": okc[2] / n[2],
            "ok_pre": okc[0] / n[0], "rec_s": rec, "wasted": wasted / max(1, len(att))}


def main(argv):
    seed, out, a = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "retry-storm.txt"), list(argv)
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: retry_storm_bench.py [--seed N] [--out FILE]")
    kv, rows, res = [("seed", seed), ("servers", C), ("timeout_ms", TIMEOUT_MS), ("replicates", REPS)], [], {}
    for rho0 in RHO0S:
        for cap in CAPS:
            for shed in (False, True):
                for name, mt, bo, bu in POLICIES:
                    rs = [run(seed + 100 * i, rho0, cap, mt, bo, bu, shed) for i in range(REPS)]
                    m = {k: sum(r[k] for r in rs) / REPS for k in ("amp_out", "amp_post", "ok_out", "ok_post", "ok_pre", "wasted")}
                    m["rec"] = [r["rec_s"] for r in rs]
                    res[(rho0, cap, shed, name)] = m
                    rows.append((rho0, cap, "shed" if shed else "serve", name, m["amp_out"], m["amp_post"], m["ok_pre"], m["ok_out"],
                                 m["ok_post"], " ".join("never" if x is None else "%d" % x for x in m["rec"])))
    for (rho0, cap, shed, name), m in res.items():
        if shed:
            continue
        k = "rho%g_cap%g_%s" % (rho0, cap, name.replace("+", "_"))
        kv.append((k + "_outage_amplification", round(m["amp_out"], 3)))
        kv.append((k + "_after_amplification", round(m["amp_post"], 3)))
        kv.append((k + "_after_ok_share", round(m["ok_post"], 3)))
    over = [(r, c) for r in RHO0S for c in CAPS if r / c > 1.0]       # cells where the outage load alone exceeds the capacity
    def recovered(shed, name):
        return sum(all(x is not None for x in res[(r, c, shed, name)]["rec"]) for r, c in over)
    bud = [res[(r, c, s, n)]["amp_out"] for r in RHO0S for c in CAPS for s in (False, True) for n in ("none+budget", "jitter+budget")]
    unb = [res[(r, c, s, n)]["amp_out"] for r, c in over for s in (False, True) for n in ("none", "expo", "jitter")]
    kv.append(("overload_cells", len(over)))
    kv.append(("budget_max_outage_amplification", round(max(bud), 3)))
    kv.append(("no_budget_min_outage_amplification_in_overload", round(min(unb), 3)))
    for sh in (False, True):
        for name in ("single", "jitter", "jitter+budget"):
            kv.append(("overload_cells_recovered_in_%gs_%s_%s_of_%d" % (POST_S, "shed" if sh else "serve", name.replace("+", "_"), len(over)),
                       recovered(sh, name)))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# rho0  cap  server policy         amp_outage amp_after ok_pre ok_outage ok_after  seconds_to_recover(per replicate)\n")
        for r in rows:
            f.write("# %-5g %-4g %-6s %-14s %-10.3f %-9.3f %-6.3f %-9.3f %-8.3f %s\n" % r)
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
