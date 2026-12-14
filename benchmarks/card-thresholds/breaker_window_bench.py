#!/usr/bin/env python3
"""Measure the circuit-breaker-and-bulkhead-isolation reversal trigger: does "open above 50 percent errors over a 10 s window
with at least 20 calls" open on noise, and does it open on a real outage?  Stdlib only, deterministic (seeded random.Random).

usage: breaker_window_bench.py [--seed N] [--out FILE]
Model: Poisson call arrivals at RATE calls/s, each failing independently with probability p; a sliding 10 s window re-evaluated at
every call; the breaker opens when the window holds >= MINCALLS calls and more than 50 percent of them failed.  (1) False opens:
24 simulated hours at baseline error p, the window is cleared after an open (the breaker is taken to close at once).  (2) Outage:
a 10 s warm-up at baseline p = 1 percent, then every call fails; share of runs that open within 30 s.  Writes FILE (default
results/breaker-window.txt next to this script): `key = value` lines, then a table.  See README for what does not transfer."""
import os, random, sys
from collections import deque

WINDOW, THRESH = 10.0, 0.5                           # window seconds, failure ratio above which the breaker opens
MINS = (3, 5, 10, 20)                                # minimum calls in the window; 20 is the card's
RATES = (1, 2, 5)                                    # calls per second for the false-open runs
BASES = (0.01, 0.05, 0.2)                            # baseline error rates
DAY = 86400.0
OUT_RATES = (0.5, 1, 2, 3, 4, 5, 10, 20, 50)         # calls per second for the outage runs
OUT_TRIALS, OUT_HORIZON, OUT_BASE = 1000, 30.0, 0.01
CARD_MIN = 20


def false_opens(rnd, rate, p, minc):
    """opens per simulated day at steady baseline error rate p"""
    win, bad, t, opens = deque(), 0, 0.0, 0
    while True:
        t += rnd.expovariate(rate)
        if t > DAY:
            return opens
        while win and win[0][0] <= t - WINDOW:
            bad -= win.popleft()[1]
        f = rnd.random() < p
        win.append((t, f))
        bad += f
        if len(win) >= minc and bad > THRESH * len(win):
            opens += 1
            win.clear(); bad = 0


def outage_opens(rnd, rate, minc):
    """True when a total outage starting at t = 0 opens the breaker within OUT_HORIZON seconds"""
    win, bad, t = deque(), 0, -WINDOW
    while t <= OUT_HORIZON:
        t += rnd.expovariate(rate)
        while win and win[0][0] <= t - WINDOW:
            bad -= win.popleft()[1]
        f = True if t >= 0 else rnd.random() < OUT_BASE
        win.append((t, f))
        bad += f
        if t >= 0 and len(win) >= minc and bad > THRESH * len(win):
            return t <= OUT_HORIZON
    return False


def main(argv):
    seed, out = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "breaker-window.txt")
    a = argv[:]
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: breaker_window_bench.py [--seed N] [--out FILE]")
    rnd = random.Random(seed)
    kv, fo, ot = [("seed", seed), ("window_s", WINDOW), ("threshold_ratio", THRESH), ("outage_trials", OUT_TRIALS)], [], []
    for p in BASES:
        for rate in RATES:
            for m in MINS:
                n = false_opens(rnd, rate, p, m)
                fo.append((p, rate, m, n))
                if m == CARD_MIN:
                    kv.append(("card_rule_false_opens_per_day_err%gpct_rate%g" % (100 * p, rate), n))
    for m in (CARD_MIN, 10):
        for rate in OUT_RATES:
            share = sum(outage_opens(rnd, rate, m) for _ in range(OUT_TRIALS)) / OUT_TRIALS
            ot.append((m, rate, share))
    card = [(r, s) for m, r, s in ot if m == CARD_MIN]
    ok = [r for r, s in card if s >= 0.95]
    kv.append(("card_rule_min_rate_for_95pct_open_in_30s", min(ok)))
    kv.append(("card_rule_open_share_at_1_call_per_s", dict(card)[1]))
    kv.append(("card_rule_open_share_at_2_calls_per_s", dict(card)[2]))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# false opens per day: baseline_err  calls_per_s  min_calls  opens_per_day\n")
        for p, rate, m, n in fo:
            f.write("# %-5g %-4g %-3d %d\n" % (p, rate, m, n))
        f.write("\n# outage opens within 30 s: min_calls  calls_per_s  share_of_runs_opened\n")
        for m, rate, s in ot:
            f.write("# %-3d %-5g %.3f\n" % (m, rate, s))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
