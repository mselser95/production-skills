#!/usr/bin/env python3
"""mcnemar_power.py -- exact power of the paired McNemar test of an eval design.  (stdlib only)

Usage: python3 -I -B benchmarks/eval/mcnemar_power.py power --n N --d D (--split S | --delta X) [--sided 1|2] [--alpha A]
       python3 -I -B benchmarks/eval/mcnemar_power.py mde   --n N --d D [--sided 1|2] [--alpha A] [--power P] [--family K]
       python3 -I -B benchmarks/eval/mcnemar_power.py need  --d D (--split S | --delta X) [--sided 1|2] [--alpha A] [--power P] [--family K]
       python3 -I -B benchmarks/eval/mcnemar_power.py table [--n N] [--family K]

Model. N task pairs (one run per task and arm). Per pair: P(A passes, B fails) = p10, P(A fails, B passes) = p01,
D = p10 + p01 is the DISCORDANT probability, S = p10 / D the split, and X = p10 - p01 = D (2S - 1) the difference in
pass rate. Pairs that agree carry no information. The number of discordant pairs M ~ Bin(N, D); given M, b = the count
of (A only) ~ Bin(M, S). The test is the exact binomial on b with p0 = 1/2: one-sided p = P(Bin(M,1/2) >= b); two-sided
p = min(1, 2 P(Bin(M,1/2) >= max(b, M-b))), no reject when b = M-b. Reject iff p < alpha (the prereg's "p < 0.05").
Power = sum_M P(M) P(reject | M, S), exact, no normal approximation. Because the test is exact it is conservative
(size < alpha, often far below), so power is not smooth in N: it saw-tooths, and `need` reports both the first N that
reaches the target and the first N from which the target holds for the next 100 values.
Holm: the first Holm step tests the smallest p at alpha / K for a family of K tests; every later step uses a larger
level, so power at alpha / K (--family K) is the guaranteed (worst-case) power of a Holm-corrected test, not its average.
Within-pair independence needs no assumption here: only the (p10, p01) cell probabilities matter, pairs are iid.
"""
import argparse
import sys
from fractions import Fraction
from math import comb


def _alpha(a):
    return Fraction(str(a))


def _reject_counts(m, alpha, sided):
    """Smallest b (0..m+1) in the upper tail whose test rejects; m+1 means never. alpha is a Fraction."""
    tot = 2 ** m
    tail = 0
    best = m + 1
    for b in range(m, -1, -1):
        tail += comb(m, b)
        p_num = tail if sided == 1 else 2 * tail
        if b * 2 == m and sided == 2:
            break  # b == M-b is never a rejection of a two-sided test
        if p_num < alpha * tot:
            best = b
        else:
            break
    return best


def crit(m, alpha=0.05, sided=1):
    """Smallest count b of one arm's wins among m discordant pairs that rejects (m+1: no b can)."""
    return _reject_counts(m, _alpha(alpha), sided)


def _pmf(n, p):
    return [comb(n, k) * (p ** k) * ((1 - p) ** (n - k)) for k in range(n + 1)]


def _p_reject_given_m(m, s, c, sided):
    if c > m:
        return 0.0
    pm = _pmf(m, s)
    up = sum(pm[c:])
    if sided == 1:
        return up
    low = sum(pm[: m - c + 1])  # the mirror rejection: b <= m - c
    return up + low


def power(n, d, s, alpha=0.05, sided=1):
    """Exact power for n pairs, discordant probability d, split s = p10 / d."""
    if not (0 < d <= 1 and 0 <= s <= 1):
        raise ValueError("need 0 < d <= 1 and 0 <= s <= 1")
    a = _alpha(alpha)
    pm = _pmf(n, d)
    tot = 0.0
    for m in range(1, n + 1):
        tot += pm[m] * _p_reject_given_m(m, s, _reject_counts(m, a, sided), sided)
    return tot


def s_from_delta(d, delta):
    if not (abs(delta) <= d):
        raise ValueError("|delta| cannot exceed the discordant probability d")
    return (1 + delta / d) / 2


def mde(n, d, alpha=0.05, sided=1, target=0.8, family=1):
    """Smallest difference in pass rate delta = p10 - p01 (at discordant rate d) detected with power >= target; None if even
    split 1 (every discordant pair favours A) does not reach it. family = Holm family size (alpha / family)."""
    a = float(_alpha(alpha)) / family
    if power(n, d, 1.0, a, sided) < target:
        return None
    lo, hi = 0.5, 1.0
    for _ in range(40):
        mid = (lo + hi) / 2
        if power(n, d, mid, a, sided) >= target:
            hi = mid
        else:
            lo = mid
    return d * (2 * hi - 1)


def need_n(d, s, alpha=0.05, sided=1, target=0.8, family=1, nmax=3000, hold=100):
    """(first n reaching target, first n from which target holds for the next `hold` values)."""
    a = float(_alpha(alpha)) / family
    first = None
    ok_run = 0
    for n in range(1, nmax + 1):
        if power(n, d, s, a, sided) >= target:
            if first is None:
                first = n
            ok_run += 1
            if ok_run > hold:
                return first, n - hold
        else:
            ok_run = 0
    return first, None


def _fmt(x, w=6):
    return "n/a".rjust(w) if x is None else ("%.3f" % x).rjust(w)


def table(n, family):
    ds = (0.1, 0.2, 0.3, 0.4, 0.5)
    print("MDE = smallest pass-rate difference p10 - p01 detected with 80%% power, n = %d pairs, alpha 0.05" % n)
    print("columns: discordant rate d = p10 + p01 (share of tasks where the two arms disagree); n/a = unreachable even at 100% split")
    print("%-34s" % "test" + "".join(("d=%.1f" % d).rjust(8) for d in ds))
    rows = [("H1 one-sided, alpha 0.05", 1, 1), ("two-sided, alpha 0.05 (no correction)", 2, 1),
            ("H1b two-sided, Holm K=%d (alpha/%d)" % (family, family), 2, family)]
    for name, sd, fam in rows:
        print("%-34s" % name + "".join(_fmt(mde(n, d, 0.05, sd, 0.8, fam), 8) for d in ds))
    print("power at stated effects (n=%d), one-sided / two-sided / two-sided Holm K=%d:" % (n, family))
    for d, delta in ((0.2, 0.2), (0.3, 0.2), (0.4, 0.3), (0.5, 0.3), (0.5, 0.5)):
        s = s_from_delta(d, delta)
        print("  d=%.1f delta=%.2f (b:c = %d:%d of %d pairs)  %.3f / %.3f / %.3f" % (
            d, delta, round(n * d * s), round(n * d * (1 - s)), n, power(n, d, s, 0.05, 1), power(n, d, s, 0.05, 2),
            power(n, d, s, 0.05 / family, 2)))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="mcnemar_power.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("power", "mde", "need", "table"):
        p = sub.add_parser(name)
        p.add_argument("--n", type=int, default=28)
        p.add_argument("--d", type=float)
        p.add_argument("--split", type=float)
        p.add_argument("--delta", type=float)
        p.add_argument("--sided", type=int, choices=(1, 2), default=1)
        p.add_argument("--alpha", default="0.05")
        p.add_argument("--power", type=float, default=0.8)
        p.add_argument("--family", type=int, default=2)
    a = ap.parse_args(argv)
    try:
        if a.cmd == "table":
            table(a.n, a.family)
            return 0
        if a.d is None:
            print("mcnemar_power: --d is required", file=sys.stderr)
            return 1
        if a.cmd == "mde":
            print(mde(a.n, a.d, a.alpha, a.sided, a.power, a.family if a.family > 0 else 1))
            return 0
        if (a.split is None) == (a.delta is None):
            print("mcnemar_power: give exactly one of --split / --delta", file=sys.stderr)
            return 1
        s = a.split if a.split is not None else s_from_delta(a.d, a.delta)
        if a.cmd == "power":
            print("%.6f" % power(a.n, a.d, s, a.alpha, a.sided))
        else:
            print("first=%s stable=%s" % need_n(a.d, s, a.alpha, a.sided, a.power, a.family))
    except ValueError as e:
        print("mcnemar_power: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
