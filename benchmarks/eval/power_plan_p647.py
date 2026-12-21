#!/usr/bin/env python3
"""power_plan_p647.py -- the PREREGISTERED power analysis of the 2026-12-21 held-out A/B (p647).  stdlib only, exact (no simulation), no network.

  report            the whole analysis (default): required n per comparison, cost against the cap, CMH stratification, run order
  --check           the invariants the doc quotes: CMH hand values (8,2)+(5,3) -> chi2 3.556, exact p 0.0963; the generalised DP == the
                    shipped sequential_mcnemar.dp; the pool is 96 tasks; the cost arithmetic. Exit 1 on a mismatch.
  order             the frozen run order of the pool (proportional interleave over languages), one <family>/<task> per line
  --recount         recount the pool from the branch commits with `git show <sha> --name-status` (needs those commits in the object store)

Model (docs/notes/cycles/2026-12-21-heldout-power-plan.md). A pair = one task run under arm A and arm B. P(A pass, B fail) = p10, P(A fail, B pass)
= p01, D = p10 + p01 is the DISCORDANCE rate, X = p10 - p01 the pass-rate gap. Ties carry no information. The test is the exact two-sided binomial
on the discordant counts (sequential_mcnemar.pvalue); the stratified (CMH) test sums the discordant counts over strata, so for a fixed pooled
(D, X) it is the same test as the pooled one (report.py mh_paired); strata change what is valid and what is detectable, not the arithmetic.
Sequential design = sequential_mcnemar.py as shipped: looks at 25/50/75/100 total pairs, two-sided bounds 0.0007/0.0075/0.0225/0.0599,
non-binding futility at looks 1 and 2. The generalised DP below lets p10, p01 vary with the position of the pair in the run order (strata).
Exit: 0 | 1 --check mismatch | 2 bad usage.
"""
import importlib.util
import math
import os
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))


def _load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


sm = _load("sequential_mcnemar")

CELL_USD = 0.31          # per (task, arm) cell, the prior pass
CAP_USD = 125.0          # owner cap
TARGET = 0.80            # power
ALPHA = (1, 20)          # fixed-sample two-sided alpha as (num, den)
BASE_D = 0.30            # the stated discordance assumption
D_GRID = (0.20, 0.30, 0.40)
PRUNE = 1e-13            # DP states below this probability are dropped (total error << 1e-9, stated)
CODE = ("python", "go", "rust", "node")   # the languages whose tasks are code; the rest are text (sql, markdown, yaml)
COMPARISONS = (          # name, pass rates (A, B) or None, gap X
    ("skill vs superpowers (0.74 vs 0.59)", 0.15),
    ("skill vs bare +0.05", 0.05),
    ("skill vs bare +0.10", 0.10),
)
BRANCHES = ("4bfb4616", "57b59698", "19e9b66e", "65d7b725", "0387925d", "7f32deb0", "e52fcde4", "666c7725", "defbc25a", "0adba5b2", "62236e33", "8c247310")
MODIFY_ONLY = ("30391f2f", "1dfc80dc")   # grader changes: no new task


# ---------------------------------------------------------------- pool
def read_pool(path=None):
    """-> [(sha, family, task, language)] from power-p647-pool.tsv"""
    out = []
    for line in open(path or os.path.join(HERE, "power-p647-pool.tsv"), encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        sha, ft, lang = line.rstrip("\n").split("\t")
        fam, task = ft.split("/", 1)
        out.append((sha, fam, task, lang))
    return out


def counts(pool, col):
    c = {}
    for r in pool:
        c[r[col]] = c.get(r[col], 0) + 1
    return dict(sorted(c.items()))


def recount():
    """Recount from git: new task.json files per branch commit (status A), language from the blob."""
    import json
    out = []
    for sha in BRANCHES:
        ns = subprocess.run(["git", "show", sha, "--name-status", "--format="], capture_output=True, text=True, check=True).stdout
        for ln in ns.splitlines():
            st, _, path = ln.partition("\t")
            parts = path.split("/")
            if st == "A" and len(parts) == 6 and parts[:3] == ["benchmarks", "eval", "corpus"] and parts[5] == "task.json" and not parts[4].startswith("_"):
                blob = subprocess.run(["git", "show", "%s:%s" % (sha, path)], capture_output=True, text=True, check=True).stdout
                out.append((sha, parts[3], parts[4], json.loads(blob)["language"]))
    return out


def run_order(pool):
    """Frozen proportional interleave over languages (largest deficit first, ties: larger stratum then name): every prefix has each language
    within one task of its share, so the looks at 25/50/75 see the pool's language mix. Within a language: family then task name."""
    by = {}
    for r in sorted(pool, key=lambda r: (r[3], r[1], r[2])):
        by.setdefault(r[3], []).append(r)
    n = len(pool)
    placed = {k: 0 for k in by}
    out = []
    for i in range(n):
        k = max((k for k in by if placed[k] < len(by[k])), key=lambda k: (len(by[k]) * (i + 1) / n - placed[k], len(by[k]), k))
        out.append(by[k][placed[k]])
        placed[k] += 1
    return out


# ---------------------------------------------------------------- exact engines
def seq_run(probs, looks=None, bounds=None, futility=None):
    """The shipped sequential rule (sequential_mcnemar.dp) with per-position probabilities. probs(i) -> (p10, p01) for the i-th pair (0-based).
    Returns {'rej': [P(reject at look k)], 'total': P(reject), 'en': E[pairs]}."""
    looks = sm.LOOKS if looks is None else looks
    bounds = sm.BOUNDS if bounds is None else bounds
    futility = sm.FUTILITY if futility is None else futility
    st = {(0, 0): 1.0}
    rej = []
    en = 0.0
    prev = 0
    for k, n in enumerate(looks):
        for i in range(prev, n):
            p10, p01 = probs(i)
            ns = {}
            for (w, l), pr in st.items():
                for dw, dl, q in ((1, 0, p10), (0, 1, p01), (0, 0, 1.0 - p10 - p01)):
                    if q > 0 and pr * q >= PRUNE:
                        key = (w + dw, l + dl)
                        ns[key] = ns.get(key, 0.0) + pr * q
            st = ns
        prev = n
        nxt = {}
        r = 0.0
        for (w, l), pr in st.items():
            if w + l > 0 and sm.pvalue(w, l) <= bounds[k]:
                r += pr
                en += pr * n
            elif k == len(looks) - 1:
                en += pr * n
            elif n in futility and w - l <= futility[n]:
                en += pr * n
            else:
                nxt[(w, l)] = pr
        rej.append(r)
        st = nxt
    return {"rej": rej, "total": sum(rej), "en": en}


def fixed_curve_het(probs, nmax, alpha=ALPHA):
    """Fixed-sample exact two-sided power at every n = 1..nmax with per-position probabilities (the stratified, interleaved run)."""
    st = {(0, 0): 1.0}
    cur = []
    for i in range(nmax):
        p10, p01 = probs(i)
        ns = {}
        for (w, l), pr in st.items():
            for dw, dl, q in ((1, 0, p10), (0, 1, p01), (0, 0, 1.0 - p10 - p01)):
                if q > 0 and pr * q >= PRUNE:
                    key = (w + dw, l + dl)
                    ns[key] = ns.get(key, 0.0) + pr * q
        st = ns
        cur.append(sum(pr for (w, l), pr in st.items() if w + l > 0 and sm.pvalue(w, l) * alpha[1] <= alpha[0]))
    return cur


_ISTAR = {}


def _istar(m, alpha):
    """Largest i with exact two-sided p(i, m-i) <= alpha (integer arithmetic), -1 if none: reject iff min(b, m-b) <= i."""
    k = (m, alpha)
    if k not in _ISTAR:
        best, cum = -1, 0
        for i in range(m // 2 + 1):
            cum += math.comb(m, i)
            if i * 2 == m:
                break
            if 2 * cum * alpha[1] <= alpha[0] * 2 ** m:
                best = i
            else:
                break
        _ISTAR[k] = best
    return _ISTAR[k]


def _pmf(m, p, k):
    if p <= 0:
        return 1.0 if k == 0 else 0.0
    if p >= 1:
        return 1.0 if k == m else 0.0
    return math.exp(math.lgamma(m + 1) - math.lgamma(k + 1) - math.lgamma(m - k + 1) + k * math.log(p) + (m - k) * math.log(1 - p))


_R = {}


def _rej_given_m(m, s, alpha):
    """P(reject | M = m discordant pairs, split s) for the exact two-sided test."""
    k = (m, s, alpha)
    if k not in _R:
        i = _istar(m, alpha)
        _R[k] = 0.0 if i < 0 else sum(_pmf(m, s, b) for b in range(0, i + 1)) + sum(_pmf(m, s, b) for b in range(m - i, m + 1))
    return _R[k]


def fixed_power(n, d, x, alpha=ALPHA):
    """Exact fixed-sample two-sided power, homogeneous pairs: M ~ Bin(n, D), b | M ~ Bin(M, S), S = (D + X) / (2 D). M is summed over mean +- 9 sd
    (mass left out < 1e-18)."""
    s = (d + x) / (2 * d)
    mu, sd = n * d, math.sqrt(n * d * (1 - d))
    lo, hi = max(1, int(mu - 9 * sd)), min(n, int(mu + 9 * sd) + 1)
    return sum(_pmf(n, d, m) * _rej_given_m(m, s, alpha) for m in range(lo, hi + 1))


_NEED = {}


def fixed_need(d, x, target=TARGET, nmax=1300):
    """(first n reaching the target, first n from which it holds for all larger n up to nmax); the exact test is conservative so power saw-tooths."""
    k = (d, x, target, nmax)
    if k not in _NEED:
        first = None
        last_bad = 0
        for n in range(5, nmax + 1):
            p = fixed_power(n, d, x)
            if p >= target and first is None:
                first = n
            if p < target:
                last_bad = n
        _NEED[k] = (first, last_bad + 1 if last_bad < nmax else None)
    return _NEED[k]


# ---------------------------------------------------------------- CMH
def cmh(strata):
    """Stratified McNemar / CMH over {name: (b, c)} -> (B, C, D, chi2, p_chi2, p_exact); mirrors report.mh_paired (checked against it by the selftest)."""
    B = sum(b for b, _ in strata.values())
    C = sum(c for _, c in strata.values())
    D = B + C
    if D == 0:
        return B, C, D, 0.0, 1.0, 1.0
    chi2 = (B - C) ** 2 / D
    p_exact = min(1.0, 2.0 * sum(math.comb(D, i) for i in range(min(B, C) + 1)) / 2.0 ** D)
    return B, C, D, chi2, math.erfc(math.sqrt(chi2 / 2.0)), p_exact


# ---------------------------------------------------------------- scenarios
def split(d, x):
    return (d + x) / 2.0, (d - x) / 2.0


def scenarios(order, d, x):
    """name -> probs(i): how (D, X) vary with the language of the i-th pair in the run order. Each keeps the POOLED discordance and gap equal to (d, x)
    over the 96-task pool, so any difference to 'homogeneous' is the effect of stratum heterogeneity alone."""
    langs = [r[3] for r in order]
    n = len(langs)
    w_code = sum(1 for lg in langs if lg in CODE) / n
    out = {}
    out["homogeneous"] = lambda i: split(d, x)
    hi = 1.25   # code strata are 25 % more discordant (agents differ more where the answer is code); text strata scaled so the pool mean stays d
    lo = (1.0 - hi * w_code) / (1.0 - w_code)
    out["D varies (code x1.25)"] = lambda i: split(d * (hi if langs[i % n] in CODE else lo), x * (hi if langs[i % n] in CODE else lo))
    out["effect only in code"] = lambda i: split(d, x / w_code if langs[i % n] in CODE else 0.0)
    out["mixed sign (code 2x, text <0)"] = lambda i: split(d, 2 * x if langs[i % n] in CODE else (x - 2 * x * w_code) / (1.0 - w_code))
    return out


def first_look_reaching(rej, looks, target=TARGET):
    c = 0.0
    for r, n in zip(rej, looks):
        c += r
        if c >= target:
            return n
    return None


def usd(pairs, arms):
    return pairs * arms * CELL_USD


# ---------------------------------------------------------------- report
def report():
    pool = read_pool()
    order = run_order(pool)
    langs, fams = counts(pool, 3), counts(pool, 1)
    out = []
    w = out.append
    w("pool: %d fresh blind held-out tasks, %d languages, %d families (not on the base; branches listed in power-p647-pool.tsv)" % (len(pool), len(langs), len(fams)))
    w("  by language: " + ", ".join("%s %d" % kv for kv in langs.items()))
    w("  by family:   " + ", ".join("%s %d" % (k.replace("prod-", ""), v) for k, v in fams.items()))
    w("design: looks %s, bounds %s, futility (w-l <=) %s; cell USD %.2f; cap USD %.0f; target power %.0f%%" % (sm.LOOKS, sm.BOUNDS, sm.FUTILITY, CELL_USD, CAP_USD, 100 * TARGET))
    w("")
    w("1. ASSUMED DISCORDANCE. Base D = %.2f (grid %s). skill 0.74 vs superpowers 0.59 with D = .30 is p10 = .225, p01 = .075, p11 = .515: phi = %.2f" % (
        BASE_D, "/".join("%.2f" % v for v in D_GRID), _phi(0.74, 0.59, BASE_D)))
    w("   (D can be no lower than the gap 0.15; D = .20 is phi %.2f, D = .40 is phi %.2f). Single runs (n=1 per cell) make D larger than a re-run would; .30 is a" % (
        _phi(0.74, 0.59, 0.20), _phi(0.74, 0.59, 0.40)))
    w("   mid-grid ASSUMPTION, not a measurement: the prior pass is the only evidence and it has p = 0.15-0.19.")
    w("")
    w("2. SEQUENTIAL (as implemented, 100-pair schedule): cumulative power by look; E[pairs]; n needed = first look with cumulative power >= 80%.")
    w("   %-38s %-5s %-30s %-7s %-7s %s" % ("comparison", "D", "cum. power @25/50/75/100", "E[n]", "n_need", "fixed-sample exact n (first/stable)"))
    seq = {}
    for name, x in COMPARISONS:
        for d in D_GRID:
            if d < x:
                continue
            r = seq_run(lambda i, d=d, x=x: split(d, x))
            cum, c = [], 0.0
            for v in r["rej"]:
                c += v
                cum.append(c)
            nn = first_look_reaching(r["rej"], sm.LOOKS)
            fx = fixed_need(d, x) if (d == BASE_D or x >= 0.10) else None
            seq[(name, d)] = (r, cum, nn, fx)
            w("   %-38s %-5.2f %-30s %-7.1f %-7s %s" % (name, d, "/".join("%.3f" % v for v in cum), r["en"], nn or ">100",
                                                      ("%s/%s" % fx) if fx else "-"))
    w("   (a '>100' comparison cannot reach 80% inside the preregistered schedule; the fixed-sample n is the one-look exact test, out of schedule.)")
    w("")
    w("3. COST (cells x USD %.2f; skill arm shared when several comparisons run on the same tasks)" % CELL_USD)
    w("   %-38s %-4s %-14s %-14s %-12s %s" % ("comparison (D=.30)", "arms", "E[n] pairs", "E[cost] USD", "cost@100", "fixed-sample n -> USD, fits cap?"))
    for name, x in COMPARISONS:
        r, cum, nn, fx = seq[(name, BASE_D)]
        nf = fx[1] if fx and fx[1] else None
        w("   %-38s %-4d %-14.1f %-14.2f %-12.2f %s" % (name, 2, r["en"], usd(r["en"], 2), usd(100, 2),
                                                      ("n=%d -> %.2f, %s" % (nf, usd(nf, 2), "fits" if usd(nf, 2) <= CAP_USD else "EXCEEDS")) if nf else "-"))
    w("   bundles on the SAME tasks: skill+superpowers+bare (3 arms) @96 = USD %.2f; + agent-skills (4 arms) @96 = USD %.2f; two separate 2-arm runs @96 = USD %.2f" % (
        usd(96, 3), usd(96, 4), 2 * usd(96, 2)))
    w("")
    w("4. STRATIFICATION (CMH over language; same pooled D=%.2f, same pooled gap; positions follow the frozen interleaved run order)" % BASE_D)
    w("   %-38s %-32s %-26s %s" % ("comparison", "scenario", "seq cum. power @25/50/75/100", "n_need"))
    for name, x in COMPARISONS[:1] + COMPARISONS[2:]:
        for sc, probs in scenarios(order, BASE_D, x).items():
            r = seq_run(probs)
            c, cum = 0.0, []
            for v in r["rej"]:
                c += v
                cum.append(c)
            w("   %-38s %-32s %-26s %s" % (name, sc, "/".join("%.3f" % v for v in cum), first_look_reaching(r["rej"], sm.LOOKS) or ">100"))
    w("   the stratified test sums discordant counts over strata, so heterogeneity changes power only through the pooled mean and variance of B-C;")
    w("   what stratification buys is validity (no pooling across languages when rates differ: report.py refuses it), not a smaller n.")
    w("")
    n_alone = fixed_need(BASE_D, 0.15)[1]
    w("   fixed-sample exact test of ONE stratum alone (alpha .05, D=%.2f): %d pairs are needed at gap .15 in every stratum, so the sum over %d languages would be %d;" % (
        BASE_D, n_alone, len(langs), n_alone * len(langs)))
    w("   the pooled CMH needs %d in total. The pool's own counts, expected discordant pairs (D x tasks) and power of that stratum ALONE:" % n_alone)
    w("   %-12s %-6s %-12s %-9s %-9s" % ("language", "tasks", "E[discord.]", "power@.15", "power@.10"))
    for lg, k in langs.items():
        w("   %-12s %-6d %-12.1f %-9.3f %-9.3f" % (lg, k, k * BASE_D, fixed_power(k, BASE_D, 0.15), fixed_power(k, BASE_D, 0.10)))
    w("   %-12s %-6s %-12s %-9s %-9s" % ("family", "tasks", "E[discord.]", "power@.15", "power@.10"))
    for fm, k in fams.items():
        w("   %-12s %-6d %-12.1f %-9.3f %-9.3f" % (fm.replace("prod-", ""), k, k * BASE_D, fixed_power(k, BASE_D, 0.15), fixed_power(k, BASE_D, 0.10)))
    w("   (per-language / per-family cells are DESCRIPTIVE: none reaches 80% alone, which is why the decision is the pooled CMH over language.)")
    w("")
    w("5. LAST LOOK AT THE POOL SIZE. The pool has %d tasks, the schedule's last look is 100. Type-I with looks (25, 50, 75, %d) and the shipped bounds:" % (len(pool), len(pool)))
    looks = (25, 50, 75, len(pool))
    worst = 0.0
    for q in sm.Q_GRID:
        a = seq_run(lambda i, q=q: (q / 2, q / 2), looks=looks, futility={})["total"]
        worst = max(worst, a)
    w("   max type-I over q = 0.2..0.6 (futility ignored): %.4f (limit %.2f)" % (worst, sm.ALPHA_TOTAL))
    for name, x in COMPARISONS[:1] + COMPARISONS[2:]:
        r = seq_run(lambda i, x=x: split(BASE_D, x), looks=looks)
        c, cum = 0.0, []
        for v in r["rej"]:
            c += v
            cum.append(c)
        w("   %-38s D=.30 cum. power @25/50/75/%d: %s  E[n] %.1f" % (name, len(pool), "/".join("%.3f" % v for v in cum), r["en"]))
    w("")
    first = fixed_need(BASE_D, 0.15)[1]
    w("6. RECOMMENDATION (derived from the numbers above).")
    w("   first: skill vs superpowers, 2 arms, frozen run order, looks 25/50/75/%d. At the observed gap and D=%.2f the exact fixed-sample n is %d pairs (USD %.2f);" % (
        len(pool), BASE_D, first, usd(first, 2)))
    w("   inside the %d-task pool the sequential power is %.2f (D=.30) and %.2f (D=.20): a pre-registered hope, not a guarantee. Worst-case cost %d pairs x 2 arms = USD %.2f"
      % (len(pool), seq_run(lambda i: split(BASE_D, 0.15), looks=looks)["total"], seq_run(lambda i: split(0.20, 0.15), looks=looks)["total"], len(pool), usd(len(pool), 2)))
    w("   (cap USD %.0f, fits, USD %.2f left); expected cost %.2f." % (CAP_USD, CAP_USD - usd(len(pool), 2), usd(seq_run(lambda i: split(BASE_D, 0.15), looks=looks)["en"], 2)))
    nb = fixed_need(BASE_D, 0.10)[1]
    w("   NOT run: skill vs bare. +0.10 needs %d pairs (USD %.2f), +0.05 needs %d (USD %.2f): both exceed the cap, and the sequential schedule reaches only %.2f / %.2f power." % (
        nb, usd(nb, 2), fixed_need(BASE_D, 0.05)[1], usd(fixed_need(BASE_D, 0.05)[1], 2),
        seq_run(lambda i: split(BASE_D, 0.10), looks=looks)["total"], seq_run(lambda i: split(BASE_D, 0.05), looks=looks)["total"]))
    return out, {"worst_typeI_96": worst}


def _phi(pa, pb, d):
    p10 = (d + (pa - pb)) / 2
    p11 = pa - p10
    den = math.sqrt(pa * (1 - pa) * pb * (1 - pb))
    return (p11 - pa * pb) / den


def check():
    bad = []
    pool = read_pool()
    if len(pool) != 96 or len({(r[1], r[2]) for r in pool}) != 96:
        bad.append("pool is %d rows, want 96 distinct" % len(pool))
    if sum(counts(pool, 3).values()) != 96 or counts(pool, 3).get("python") != 37:
        bad.append("language counts drifted: %s" % counts(pool, 3))
    o = run_order(pool)
    if sorted(r[2] for r in o) != sorted(r[2] for r in pool):
        bad.append("run order is not a permutation of the pool")
    B, C, D, chi2, pchi, pex = cmh({"a": (8, 2), "b": (5, 3)})
    if (B, C, D) != (13, 5, 18) or abs(chi2 - 64 / 18) > 1e-12 or abs(round(chi2, 3) - 3.556) > 1e-9 or abs(pex - 25232 / 262144) > 1e-12 or round(pex, 4) != 0.0963:
        bad.append("CMH (8,2)+(5,3): got B=%d C=%d D=%d chi2=%.4f p=%.4f, want 13/5/18, 3.556, 0.0963" % (B, C, D, chi2, pex))
    for q in (0.3, 0.4):
        a, en = sm.dp(q / 2, q / 2)
        r = seq_run(lambda i, q=q: (q / 2, q / 2))
        if abs(a - r["total"]) > 1e-9 or abs(en - r["en"]) > 1e-6:
            bad.append("generalised DP != sequential_mcnemar.dp at q=%.1f: %.6f/%.3f vs %.6f/%.3f" % (q, r["total"], r["en"], a, en))
    p1 = fixed_power(30, 0.3, 0.0)   # size under H0, conservative exact test
    if not 0 < p1 <= 0.05:
        bad.append("fixed-sample size %.4f not in (0, .05]" % p1
                   )
    if abs(usd(100, 2) - 62.0) > 1e-9 or abs(usd(96, 4) - 119.04) > 1e-9:
        bad.append("cost arithmetic")
    return bad


def main(argv):
    try:
        if "--check" in argv:
            bad = check()
            for b in bad:
                print("MISMATCH " + b)
            print("power_plan_p647 --check: %s" % ("FAILED" if bad else "ok"))
            return 1 if bad else 0
        if "--recount" in argv:
            got = recount()
            want = read_pool()
            same = sorted((r[1], r[2], r[3]) for r in got) == sorted((r[1], r[2], r[3]) for r in want)
            print("recount: %d tasks from git, %d in the pool file, %s" % (len(got), len(want), "identical" if same else "DIFFERENT"))
            return 0 if same else 1
        if argv[:1] == ["order"]:
            for r in run_order(read_pool()):
                print("%s/%s" % (r[1], r[2]))
            return 0
        if argv and argv[0] != "report":
            raise ValueError("usage: [report] | --check | order | --recount")
        lines, _ = report()
        print("\n".join(lines))
        return 0
    except (ValueError, OSError, subprocess.CalledProcessError) as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
