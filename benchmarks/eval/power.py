#!/usr/bin/env python3
"""power.py -- how many reps does an eval promotion decision need?  (stdlib only)

Usage: python3 -I -B benchmarks/eval/power.py [--json] [--by-variant] [--alpha A] [--power P] FILE...

1. Estimate. Rows are grouped into CELLS by (host, skill, split, task, arm, skill_sha). A cell is the unit
   whose reps are exchangeable: same task, same arm, same skill TREE (skill_sha). A (host, skill, split, task,
   arm) whose rows carry more than one skill_sha is flagged TREE-CHANGED and its cells are NEVER pooled. Per
   cell: n, k, p_hat = k/n, its exact Clopper-Pearson 95% interval (ci95; a pass rate is never shown without N and interval) and the unbiased run-to-run variance s2 = n/(n-1) p_hat (1-p_hat) (n >= 2, else n/a).
2. Size. Sizing is per task, two arms, two-sided, alpha (default 0.05), power (default 0.8):
   - UNPAIRED: exact two-sided Fisher test, n reps per arm; power by exact enumeration of the (x, y) outcomes.
   - PAIRED (McNemar, exact): n task-rep pairs; the discordant counts (b, c) are multinomial with
     P(skill pass, bare fail) = p1 (1-p2) and P(skill fail, bare pass) = (1-p1) p2 (within-pair independence
     is assumed -- positive within-pair correlation would lower the discordant rate; the number is then
     optimistic or pessimistic depending on the correlation, so treat it as the planning figure, not a bound).
     Test: two-sided exact binomial on the discordant pairs.
   Exact tests are used throughout; no normal approximation, so there is no validity condition on n or p.
3. False promotion. A rule "promote when the skill cell passes >= k of n and the bare cell passes <= j of n"
   has, when the skill adds NOTHING (both arms pass with the same probability p0), the false-promotion
   probability P(Bin(n,p0) >= k) * P(Bin(n,p0) <= j) (independent arms).
4. Prompt sensitivity (rows carry `prompt_variant` only for a task with prompt.variants/, lib/variant.py). Reps of one cell that ran
   different wordings are not exchangeable, so the cell's variants are listed: per cell with >= 2 variants, n/k/p per variant and the
   spread max p - min p. `--by-variant` splits the cells by variant instead (each (cell, variant) is then its own cell). Rows without the
   field behave exactly as before (no section, no JSON key).
Exit 2 on no readable rows, 1 on bad input.
"""
import json
import sys
from functools import lru_cache
from math import comb


def die(msg, rc=1):
    print("power: " + msg, file=sys.stderr)
    sys.exit(rc)


def load(paths):
    rows = []
    for p in paths:
        try:
            fh = open(p, encoding="utf-8")
        except OSError as e:
            die("cannot read %s: %s" % (p, e))
        with fh:
            for i, line in enumerate(fh, 1):
                if not line.strip():
                    continue
                try:
                    d = json.loads(line)
                except ValueError:
                    die("%s:%d: not json" % (p, i))
                if isinstance(d, dict) and isinstance(d.get("pass"), bool) and d.get("task") and d.get("arm"):
                    if d.get("skill_tree_sha"):   # the content hash of the tree actually loaded outranks the repo-history skill_sha (MUT:no-tree-sha)
                        d["skill_sha"] = d["skill_tree_sha"]
                    rows.append(d)
    if not rows:
        die("no readable rows", 2)
    return rows


# ---- estimation -----------------------------------------------------------------------------------

def cp_interval(n, k, conf=0.95):
    """Clopper-Pearson exact two-sided interval for k passes in n reps (bisection on the binomial tail; stdlib only).
    Lower: the p at which P(X >= k) = a/2; upper: the p at which P(X <= k) = a/2. k=0 -> lower 0; k=n -> upper 1."""
    a = 1 - conf

    def tail_ge(p):
        return sum(comb(n, i) * p ** i * (1 - p) ** (n - i) for i in range(k, n + 1))

    def tail_le(p):
        return sum(comb(n, i) * p ** i * (1 - p) ** (n - i) for i in range(0, k + 1))

    def bis(f, target, increasing):
        lo, hi = 0.0, 1.0
        for _ in range(60):
            mid = (lo + hi) / 2
            if (f(mid) < target) == increasing:
                lo = mid
            else:
                hi = mid
        return (lo + hi) / 2
    lower = 0.0 if k == 0 else bis(tail_ge, a / 2, True)
    upper = 1.0 if k == n else bis(tail_le, a / 2, False)
    return lower, upper


def variant_spread(rows):
    """cells (host, skill, split, task, arm, skill_sha) that ran >= 2 prompt variants: per-variant n/k/p and spread = max p - min p."""
    c = {}
    for r in rows:
        if r.get("prompt_variant") is None:
            continue
        k = (r.get("host"), r.get("skill"), r.get("split"), r["task"], r["arm"], r.get("skill_sha"))
        c.setdefault(k, {}).setdefault(str(r["prompt_variant"]), []).append(1 if r["pass"] else 0)
    out = []
    for k, per in sorted(c.items(), key=lambda kv: tuple(str(x) for x in kv[0])):
        if len(per) < 2:
            continue
        v = {n: {"n": len(x), "k": sum(x), "p": sum(x) / len(x)} for n, x in sorted(per.items())}
        ps = [e["p"] for e in v.values()]
        out.append({"host": k[0], "skill": k[1], "split": k[2], "task": k[3], "arm": k[4], "tree": k[5], "variants": v, "spread": max(ps) - min(ps)})
    return out


def cells(rows, by_variant=False):
    c = {}
    for r in rows:
        k = (r.get("host"), r.get("skill"), r.get("split"), r["task"] + ("@" + str(r["prompt_variant"]) if by_variant and r.get("prompt_variant") is not None else ""),
             r["arm"], r.get("skill_sha"))
        c.setdefault(k, []).append(1 if r["pass"] else 0)
    out = []
    trees = {}
    for k in c:
        trees.setdefault(k[:5], set()).add(k[5])
    for k, v in sorted(c.items(), key=lambda kv: tuple(str(x) for x in kv[0])):
        n, s = len(v), sum(v)
        p = s / n
        s2 = n / (n - 1) * p * (1 - p) if n >= 2 else None
        out.append({"host": k[0], "skill": k[1], "split": k[2], "task": k[3], "arm": k[4], "tree": k[5],
                    "n": n, "k": s, "p": p, "s2": s2, "ci95": list(cp_interval(n, s)), "tree_changed": len(trees[k[:5]]) > 1})
    return out


# ---- exact tests ----------------------------------------------------------------------------------

def binom_pmf(n, p):
    return [comb(n, i) * p ** i * (1 - p) ** (n - i) for i in range(n + 1)]


@lru_cache(maxsize=None)
def fisher_reject(n, alpha, sides=2):
    """set of (x, y): x passes of n in arm 1, y passes of n in arm 2, where Fisher rejects equality."""
    rej = set()
    for x in range(n + 1):
        for y in range(n + 1):
            m = x + y
            tot = comb(2 * n, m)
            lo, hi = max(0, m - n), min(n, m)
            pm = lambda a: comb(n, a) * comb(n, m - a) / tot
            pobs = pm(x)
            if sides == 2:
                p = sum(pm(a) for a in range(lo, hi + 1) if pm(a) <= pobs * (1 + 1e-9))  # MUT:two-sided
            else:
                p = sum(pm(a) for a in range(x, hi + 1))
            if p <= alpha:
                rej.add((x, y))
    return rej


def power_unpaired(n, p1, p2, alpha):
    rej = fisher_reject(n, alpha)
    a, b = binom_pmf(n, p1), binom_pmf(n, p2)
    return sum(a[x] * b[y] for x, y in rej)


@lru_cache(maxsize=None)
def mcnemar_reject(n, alpha):
    rej = set()
    for b in range(n + 1):
        for c in range(n + 1 - b):
            d = b + c
            if d == 0:
                continue
            m = min(b, c)
            p = min(1.0, 2 * sum(comb(d, i) for i in range(m + 1)) / 2 ** d)
            if p <= alpha:
                rej.add((b, c))
    return rej


def power_paired(n, p1, p2, alpha):
    p10, p01 = p1 * (1 - p2), (1 - p1) * p2
    p00 = 1 - p10 - p01
    tot = 0.0
    for b, c in mcnemar_reject(n, alpha):
        tot += comb(n, b) * comb(n - b, c) * p10 ** b * p01 ** c * p00 ** (n - b - c)
    return tot


def size(fn, p1, p2, alpha, power, nmax=60):
    if abs(p1 - p2) < 1e-12:
        return None
    for n in range(1, nmax + 1):
        if fn(n, p1, p2, alpha) >= power:
            return n
    return ">%d" % nmax


# ---- false promotion ------------------------------------------------------------------------------

def false_promotion(n, k, j, p0):
    a = binom_pmf(n, p0)
    return sum(a[k:]) * sum(a[: j + 1])


RULES = (("N=1 (skill 1/1, bare 0/1)", 1, 1, 0), ("N=3 (skill >=2/3, bare <=1/3)", 3, 2, 1))
GRID_BASE = (0.1, 0.3, 0.5)
GRID_DELTA = (0.2, 0.3, 0.4, 0.5)


def analyse(rows, alpha, power, by_variant=False):
    cs = cells(rows, by_variant)
    s2s = [c["s2"] for c in cs if c["s2"] is not None and not c["tree_changed"]]
    res = {"alpha": alpha, "power": power, "sides": 2, "cells": cs,
           "mean_within_cell_s2": (sum(s2s) / len(s2s)) if s2s else None, "n_cells_with_s2": len(s2s),
           "tree_changed_groups": sorted({"/".join(str(x) for x in (c["host"], c["skill"], c["split"], c["task"], c["arm"]))
                                          for c in cs if c["tree_changed"]})}
    sizing = []
    for p1 in GRID_BASE:
        for d in GRID_DELTA:
            p2 = round(p1 + d, 6)
            if p2 > 1:
                continue
            sizing.append({"p_bare": p1, "p_skill": p2, "delta": d,
                           "n_unpaired": size(power_unpaired, p2, p1, alpha, power),
                           "n_paired": size(power_paired, p2, p1, alpha, power)})
    res["sizing"] = sizing
    vs = variant_spread(rows)
    if vs:
        res["variant_spread"] = vs
    res["sym_check"] = [power_unpaired(8, 0.2, 0.7, alpha), power_unpaired(8, 0.7, 0.2, alpha)]
    res["false_promotion"] = [{"rule": r[0], "p0": p0, "risk": false_promotion(r[1], r[2], r[3], p0)}
                              for r in RULES for p0 in (0.1, 0.3, 0.5, 0.7)]
    return res


def render(res):
    o = []
    o.append("== cells (host/skill/split/task/arm/tree): n, k, p_hat, s2 ; TREE-CHANGED never pooled ==")
    for c in res["cells"]:
        o.append("%-8s %-14s %-8s %-28s %-9s %-9s n=%-3d k=%-3d p=%.2f ci95=[%.2f,%.2f] s2=%s%s" % (
            c["host"], c["skill"], c["split"], c["task"][:28], c["arm"], str(c["tree"])[:8], c["n"], c["k"], c["p"],
            c["ci95"][0], c["ci95"][1], "n/a" if c["s2"] is None else "%.3f" % c["s2"], "  TREE-CHANGED" if c["tree_changed"] else ""))
    m = res["mean_within_cell_s2"]
    o.append("mean within-cell run-to-run variance s2 = %s over %d cells with n>=2 (binomial max is 0.250)" % (
        "n/a" if m is None else "%.3f" % m, res["n_cells_with_s2"]))
    if res.get("variant_spread"):
        o.append("")
        o.append("== prompt sensitivity: cells that ran >= 2 prompt variants (pass rate per variant, spread = max - min) ==")
        for v in res["variant_spread"]:
            o.append("%-8s %-14s %-8s %-28s %-9s spread=%.2f  %s" % (v["host"], v["skill"], v["split"], v["task"][:28], v["arm"], v["spread"],
                     "  ".join("%s %d/%d" % (n, e["k"], e["n"]) for n, e in v["variants"].items())))
    o.append("")
    o.append("== reps needed per task, alpha=%.2f two-sided, power=%.2f (exact) ==" % (res["alpha"], res["power"]))
    o.append("p_bare  p_skill  delta  n/arm(Fisher)  pairs(McNemar)")
    for s in res["sizing"]:
        o.append("%-7.2f %-8.2f %-6.2f %-14s %s" % (s["p_bare"], s["p_skill"], s["delta"], s["n_unpaired"], s["n_paired"]))
    o.append("")
    o.append("== false-promotion risk when the skill adds nothing (both arms pass with p0) ==")
    for f in res["false_promotion"]:
        o.append("%-32s p0=%.1f  risk=%.3f" % (f["rule"], f["p0"], f["risk"]))
    return "\n".join(o)


def main(argv):
    alpha, power, js, files, by_variant = 0.05, 0.8, False, [], False
    it = iter(argv)
    for a in it:
        if a == "--json":
            js = True
        elif a == "--by-variant":
            by_variant = True
        elif a in ("--alpha", "--power"):
            try:
                v = float(next(it))
            except (StopIteration, ValueError):
                die("%s needs a number" % a)
            if not 0 < v < 1:
                die("%s must be in (0,1)" % a)
            alpha, power = (v, power) if a == "--alpha" else (alpha, v)
        elif a.startswith("-"):
            die("unknown flag %s" % a)
        else:
            files.append(a)
    if not files:
        die("no files")
    res = analyse(load(files), alpha, power, by_variant)
    print(json.dumps(res, sort_keys=True) if js else render(res))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
