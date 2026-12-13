#!/usr/bin/env python3
"""Measure the cache-sizing-and-admission reversal trigger: what do 5 percent more cache items buy, and what must an
admission filter beat to earn its memory?  Stdlib only, deterministic (seeded Zipf trace, integer hashing, no wall clock).

usage: cache_admission_bench.py [--seed N] [--out FILE]
Writes FILE (default results/cache-admission.txt next to this script): `key = value` lines, then a human table.
A replay is a simulation: it measures hit ratio, never latency, and the trace is synthetic (see README for what does not transfer)."""
import bisect, os, random, sys
from collections import OrderedDict

KEYS, CAP, LEN = 100_000, 2_000, 1_000_000          # key space, cache items, trace length
SKEWS = (0.8, 1.0, 1.2)                              # Zipf exponents: mild, classic web, heavy
ITEM_BYTES = (64, 1024)                              # per-item payload sizes for the filter-share arithmetic
ROWS = 4                                             # count-min rows; 4-bit counters (0.5 byte each)


def trace(seed, s):
    rnd = random.Random(seed)
    cum, t = [], 0.0
    for i in range(1, KEYS + 1):
        t += i ** -s
        cum.append(t)
    return [bisect.bisect_left(cum, rnd.random() * t) for _ in range(LEN)]


def lru(tr, cap):
    c, hit = OrderedDict(), 0
    for k in tr:
        if k in c:
            c.move_to_end(k); hit += 1
        else:
            c[k] = 1
            if len(c) > cap:
                c.popitem(last=False)
    return hit / len(tr)


class Sketch:  # count-min with 4-bit saturating counters, halved every 10 x cap observations (TinyLFU aging)
    def __init__(self, width):
        self.w, self.t, self.n, self.limit = width, [[0] * width for _ in range(ROWS)], 0, 10 * CAP

    def _h(self, k, r):
        x = (k * 0x9E3779B97F4A7C15 + r * 0xBF58476D1CE4E5B9) & 0xFFFFFFFFFFFFFFFF
        x ^= x >> 29; x = (x * 0x94D049BB133111EB) & 0xFFFFFFFFFFFFFFFF; x ^= x >> 32
        return x % self.w

    def add(self, k):
        for r in range(ROWS):
            i = self._h(k, r)
            if self.t[r][i] < 15:
                self.t[r][i] += 1
        self.n += 1
        if self.n >= self.limit:
            self.t = [[v >> 1 for v in row] for row in self.t]; self.n = 0

    def est(self, k):
        return min(self.t[r][self._h(k, r)] for r in range(ROWS))

    def bytes(self):
        return self.w * ROWS // 2


def tinylfu(tr, cap, width):  # LRU main + frequency admission: a newcomer replaces the LRU victim only if seen more often
    c, sk, hit = OrderedDict(), Sketch(width), 0
    for k in tr:
        sk.add(k)
        if k in c:
            c.move_to_end(k); hit += 1
        elif len(c) < cap:
            c[k] = 1
        else:
            victim = next(iter(c))
            if sk.est(k) > sk.est(victim):
                c.popitem(last=False); c[k] = 1
    return hit / len(tr)


def main(argv):
    seed, out = 20261212, os.path.join(os.path.dirname(os.path.abspath(__file__)), "results", "cache-admission.txt")
    a = argv[:]
    while a:
        f = a.pop(0)
        if f == "--seed": seed = int(a.pop(0))
        elif f == "--out": out = a.pop(0)
        else: sys.exit("usage: cache_admission_bench.py [--seed N] [--out FILE]")
    kv, rows = [("seed", seed), ("keys", KEYS), ("cache_items", CAP), ("trace_len", LEN)], []
    width = 8 * CAP  # sketch sized at 8 counters per cached item per row
    for s in SKEWS:
        tr = trace(seed, s)
        base, more, filt = lru(tr, CAP), lru(tr, CAP + CAP // 20), tinylfu(tr, CAP, width)
        tag = "zipf%s" % str(s).replace(".", "")
        kv += [(tag + "_lru_hit_pct", round(100 * base, 3)),
               (tag + "_plus5pct_items_gain_points", round(100 * (more - base), 3)),
               (tag + "_filter_gain_points", round(100 * (filt - base), 3))]
        rows.append((s, base, more, filt))
    sk = Sketch(width).bytes()
    for b in ITEM_BYTES:
        kv.append(("filter_memory_share_pct_item%dB" % b, round(100 * sk / (CAP * b), 2)))
    # the card's own claim: filter memory share x (items it could hold instead) -- the gain the filter must beat
    g = {k: v for k, v in kv}
    kv.append(("max_plus5pct_items_gain_points", max(g[k] for k in g if k.endswith("plus5pct_items_gain_points"))))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        for k, v in kv:
            f.write("%s = %s\n" % (k, v))
        f.write("\n# zipf  lru_hit  lru+5%items  tinylfu(lru main)  [hit ratio]\n")
        for s, b, m, t in rows:
            f.write("# %.1f   %.4f   %.4f        %.4f\n" % (s, b, m, t))
    print("wrote", out)


if __name__ == "__main__":
    main(sys.argv[1:])
