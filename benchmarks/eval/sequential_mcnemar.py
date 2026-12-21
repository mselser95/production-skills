#!/usr/bin/env python3
"""sequential_mcnemar.py -- group-sequential exact McNemar (sign test on the discordant pairs) for a paired-binary A/B eval.

Design (notes/cycles/2026-12-17-sequential-eval.md): 4 looks at 25/50/75/100 completed pairs; two-sided exact binomial p of
(w, w+l) against 1/2 must be <= BOUNDS[k] to stop for efficacy; non-binding futility at look 1 (w-l <= 0) and look 2 (w-l <= 1).
w = pairs where B passes and A fails, l = the reverse; ties (both pass / both fail) carry no information. stdlib only, no Monte Carlo.

  decide --pairs FILE|-   one line per completed pair, in run order: "<A> <B>" with 0/1 (pass), or the letters w / l / t.
  decide --wl W L --n N   counts only (no history: only the latest look <= N is judged; the replay form is the safe one).
  --design [--check]      exact DP: type-I error over q = 0.2..0.6, power and E[n] under H0 and a 20-point gap; --check exits 1 when
                          it does not reproduce the note (alpha <= 0.05, E[n|H0] ~ 50, power ~ 0.855 and E[n] ~ 72 at q=.4).
Verdicts: CONTINUE | STOP-EFFICACY | STOP-FUTILITY | FINAL (n = last look, no efficacy: inconclusive, reported, not rerun).
Exit: 0 verdict printed, 2 bad input, 1 --design --check mismatch.
"""
import sys
from math import comb

LOOKS = (25, 50, 75, 100)
BOUNDS = (0.0007, 0.0075, 0.0225, 0.0599)
FUTILITY = {25: 0, 50: 1}  # stop (non-binding) when w - l <= value; none at 75
ALPHA_TOTAL = 0.05
Q_GRID = (0.2, 0.3, 0.4, 0.5, 0.6)
EFFECT = 0.2  # p10 - p01 under the design alternative

_P = {}


def pvalue(w, l):
    """Exact two-sided binomial p of (w, w+l) against 1/2; 1.0 with no discordant pair."""
    n = w + l
    if n == 0:
        return 1.0
    k = (w, l)
    if k not in _P:
        lo = min(w, l)
        _P[k] = min(1.0, 2.0 * sum(comb(n, i) for i in range(lo + 1)) / 2.0 ** n)
    return _P[k]


def look_decision(k, w, l):
    """Verdict at look index k with the counts so far: 'STOP-EFFICACY' | 'STOP-FUTILITY' | 'FINAL' | 'CONTINUE'."""
    if w + l > 0 and pvalue(w, l) <= BOUNDS[k]:
        return "STOP-EFFICACY"
    n = LOOKS[k]
    if k == len(LOOKS) - 1:
        return "FINAL"
    if n in FUTILITY and w - l <= FUTILITY[n]:
        return "STOP-FUTILITY"
    return "CONTINUE"


def replay(seq):
    """seq: iterable of 'w'|'l'|'t'. Returns (verdict, n_used, w, l, look_index_or_None, ignored_after_stop)."""
    seq = list(seq)
    if len(seq) > LOOKS[-1]:
        raise ValueError("more pairs (%d) than the last look (%d): no look outside the schedule" % (len(seq), LOOKS[-1]))
    w = l = 0
    for i, c in enumerate(seq, 1):
        w += c == "w"
        l += c == "l"
        if i in LOOKS:
            k = LOOKS.index(i)
            v = look_decision(k, w, l)
            if v != "CONTINUE":
                return v, i, w, l, k, len(seq) - i
    return "CONTINUE", len(seq), w, l, None, 0


def dp(p10, p01, bounds=None, futility=None):
    """Exact (reject probability, E[pairs]) by DP over (w, l); p10 = P(B pass, A fail), p01 = P(A pass, B fail)."""
    bounds = BOUNDS if bounds is None else bounds
    futility = FUTILITY if futility is None else futility
    st = {(0, 0): 1.0}
    rej = en = 0.0
    prev = 0
    last = len(LOOKS) - 1
    for k, n in enumerate(LOOKS):
        for _ in range(n - prev):
            ns = {}
            for (w, l), pr in st.items():
                for dw, dl, q in ((1, 0, p10), (0, 1, p01), (0, 0, 1.0 - p10 - p01)):
                    if q > 0:
                        key = (w + dw, l + dl)
                        ns[key] = ns.get(key, 0.0) + pr * q
            st = ns
        prev = n
        nxt = {}
        for (w, l), pr in st.items():
            if w + l > 0 and pvalue(w, l) <= bounds[k]:
                rej += pr
                en += pr * n
            elif k == last:
                en += pr * n
            elif n in futility and w - l <= futility[n]:
                en += pr * n
            else:
                nxt[(w, l)] = pr
        st = nxt
    return rej, en


def design():
    """Returns (report lines, facts dict)."""
    lines = ["design: looks %s, two-sided bounds %s, futility (w-l <=) %s, ties dropped" % (LOOKS, BOUNDS, FUTILITY)]
    facts = {"alpha": {}, "alpha_nb": {}, "power": {}, "en_h1": {}, "en_h0": {}}
    for q in Q_GRID:
        a, en = dp(q / 2, q / 2)
        nb, _ = dp(q / 2, q / 2, futility={})  # futility is non-binding: the guarantee must hold if it is ignored
        facts["alpha"][q] = a
        facts["alpha_nb"][q] = nb
        facts["en_h0"][q] = en
        lines.append("H0 q=%.1f  type-I %.4f (futility ignored %.4f)  E[n] %.1f" % (q, a, nb, en))
    for q in (0.3, 0.4, 0.5):
        pw, en = dp((q + EFFECT) / 2, (q - EFFECT) / 2)
        facts["power"][q] = pw
        facts["en_h1"][q] = en
        lines.append("H1 q=%.1f gap=%.2f  power %.4f  E[n] %.1f" % (q, EFFECT, pw, en))
    lines.append("max type-I over q grid %.4f with futility, %.4f with futility ignored (limit %.2f; the ignored one is the guarantee)" % (
        max(facts["alpha"].values()), max(facts["alpha_nb"].values()), ALPHA_TOTAL))
    return lines, facts


def design_problems(facts):
    bad = []
    mx = max(max(facts["alpha"].values()), max(facts["alpha_nb"].values()))
    if mx > ALPHA_TOTAL:
        bad.append("type-I %.4f exceeds %.2f" % (mx, ALPHA_TOTAL))
    e0 = facts["en_h0"][0.4]
    if abs(e0 - 50) > 1.5:
        bad.append("E[n|H0, q=.4] = %.1f, note says ~ 50" % e0)
    pw = facts["power"][0.4]
    if abs(pw - 0.855) > 0.005:
        bad.append("power(q=.4) = %.4f, note says 0.855" % pw)
    e1 = facts["en_h1"][0.4]
    if abs(e1 - 72.0) > 1.0:
        bad.append("E[n|H1, q=.4] = %.1f, note says 72" % e1)
    return bad


def _read_pairs(src):
    text = sys.stdin.read() if src == "-" else open(src).read()
    out = []
    for raw in text.splitlines():
        s = raw.split("#")[0].strip().lower()
        if not s:
            continue
        t = s.split()
        if len(t) == 1 and t[0] in ("w", "l", "t"):
            out.append(t[0])
        elif len(t) == 2 and all(x in ("0", "1") for x in t):
            a, b = t
            out.append("w" if (a, b) == ("0", "1") else "l" if (a, b) == ("1", "0") else "t")
        else:
            raise ValueError("bad pair line %r (want '<A> <B>' with 0/1, or w/l/t)" % raw)
    return out


def _arg(argv, name):
    i = argv.index(name)
    return argv[i + 1]


def main(argv):
    try:
        if "--design" in argv:
            lines, facts = design()
            print("\n".join(lines))
            if "--check" in argv:
                bad = design_problems(facts)
                for b in bad:
                    print("MISMATCH " + b)
                if bad:
                    return 1
                print("design reproduces the note")
            return 0
        if argv[:1] == ["decide"]:
            if "--pairs" in argv:
                v, n, w, l, k, ign = replay(_read_pairs(_arg(argv, "--pairs")))
            elif "--wl" in argv:
                i = argv.index("--wl")
                w, l, n = int(argv[i + 1]), int(argv[i + 2]), int(_arg(argv, "--n"))
                if min(w, l) < 0 or w + l > n or n > LOOKS[-1]:
                    raise ValueError("counts inconsistent with n")
                done = [j for j, x in enumerate(LOOKS) if x <= n]
                k, ign = (done[-1], 0) if done else (None, 0)
                v = look_decision(k, w, l) if k is not None else "CONTINUE"
            else:
                raise ValueError("decide needs --pairs or --wl")
            nxt = next((x for x in LOOKS if x > n), None)
            p = pvalue(w, l)
            print("%s n=%d w=%d l=%d diff=%d discordant=%d p=%.6f look=%s bound=%s next_look=%s%s" % (
                v, n, w, l, w - l, w + l, p, "-" if k is None else LOOKS[k], "-" if k is None else BOUNDS[k],
                nxt if v == "CONTINUE" else "-", (" ignored_after_stop=%d" % ign) if ign else ""))
            return 0
        raise ValueError("usage: decide --pairs FILE|- | decide --wl W L --n N | --design [--check]")
    except (ValueError, IndexError, OSError) as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
