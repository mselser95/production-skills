#!/usr/bin/env bash
# eval-mcnemar-power-selftest.sh -- proves benchmarks/eval/mcnemar_power.py (exact McNemar power, MDE, required n):
# textbook exact-binomial (sign test) critical values, closed-form power at split 1, size under the null, an INDEPENDENT seeded
# simulation of the whole test (one- and two-sided), MDE consistency (power >= 0.8 at the MDE, < 0.8 just below), Holm monotonicity,
# CLI exit codes. Hermetic. One line per case, then "N ok, M failed". Exit 0 | 1.
# Mutations (copies of the subject): MUT:ge (strict p < alpha becomes <=), MUT:nodouble (two-sided p not doubled),
# MUT:dropn (the m = n term of the power sum dropped), MUT:noholm (family ignored in mde).
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the sign-test values are the published binomial-table entries
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/mcnemar_power.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mcnemar-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
cat >"$tmp/cases.py" <<'PY'
import importlib.util, random, sys
from math import comb, fsum
spec = importlib.util.spec_from_file_location("mp", sys.argv[1]); mp = importlib.util.module_from_spec(spec); spec.loader.exec_module(mp)
which = sys.argv[2]
def tail(m, b):  # independent: P(Bin(m, 1/2) >= b) as a float
    return fsum(comb(m, k) for k in range(b, m + 1)) / 2.0 ** m
def sim(n, d, s, sided, alpha, reps, seed):
    rng = random.Random(seed); rej = 0
    for _ in range(reps):
        b = c = 0
        for _ in range(n):
            u = rng.random()
            if u < d * s: b += 1
            elif u < d: c += 1
        m = b + c
        if m == 0: continue
        hi = max(b, c)
        p = tail(m, hi) if sided == 1 else min(1.0, 2 * tail(m, hi))
        if p < alpha and (sided == 2 or b > c) and b != c: rej += 1
    return rej / reps
def check(label, cond):
    print(("ok   " if cond else "FAIL ") + label)
    return 0 if cond else 1
bad = 0
if which == "textbook":
    bad += check("one-sided m=5 all one way: p=1/32 rejects, crit 5", mp.crit(5, 0.05, 1) == 5)
    bad += check("one-sided m=4 never rejects (best p=1/16)", mp.crit(4, 0.05, 1) == 5)
    bad += check("one-sided m=10: b>=9 rejects (p=0.0107), b=8 does not (p=0.0547)", mp.crit(10, 0.05, 1) == 9)
    bad += check("one-sided m=8: crit 7 (p=0.035; b=6 p=0.145)", mp.crit(8, 0.05, 1) == 7)
    bad += check("two-sided m=5 never rejects (p=1/16), m=6 all one way rejects (p=1/32)", mp.crit(5, 0.05, 2) == 6 and mp.crit(6, 0.05, 2) == 6)
    bad += check("two-sided m=10: crit 9 (2p=0.021; b=8 2p=0.109)", mp.crit(10, 0.05, 2) == 9)
    bad += check("strict inequality: m=1 b=1 has p=0.5, alpha 0.5 does NOT reject", mp.crit(1, 0.5, 1) == 2)
elif which == "closed":
    # split 1, d=1: power is 1 iff n >= 5 (one-sided), 0 below; d<1 -> P(M >= 5)
    bad += check("d=1 s=1 n=5 one-sided power 1, n=4 power 0", abs(mp.power(5, 1, 1, 0.05, 1) - 1) < 1e-12 and mp.power(4, 1, 1, 0.05, 1) == 0)
    want = fsum(comb(28, m) * 0.3 ** m * 0.7 ** (28 - m) for m in range(5, 29))
    bad += check("n=28 d=0.3 s=1 one-sided power == P(Bin(28,.3) >= 5) = %.6f" % want, abs(mp.power(28, 0.3, 1, 0.05, 1) - want) < 1e-9)
    bad += check("n=28 d=0.3 s=1 two-sided power == P(Bin(28,.3) >= 6)", abs(mp.power(28, 0.3, 1, 0.05, 2) - fsum(comb(28, m) * 0.3 ** m * 0.7 ** (28 - m) for m in range(6, 29))) < 1e-9)
    z = mp.power(28, 0.5, 0.5, 0.05, 1)
    bad += check("null (s=.5): one-sided size %.4f is positive and <= 0.05 (exact tests are conservative)" % z, 0 < z <= 0.05)
    z2 = mp.power(28, 0.5, 0.5, 0.05, 2)
    bad += check("null (s=.5): two-sided size %.4f is positive and <= 0.05" % z2, 0 < z2 <= 0.05)
    bad += check("power is increasing in the split (n=28 d=.4)", all(mp.power(28, .4, s, .05, 1) <= mp.power(28, .4, s + .05, .05, 1) + 1e-12 for s in (.5, .6, .7, .8, .9)))
elif which == "sim":
    for (n, d, s, sd) in ((28, 0.4, 0.8, 1), (28, 0.4, 0.8, 2), (28, 0.3, 0.9, 1), (28, 0.5, 0.7, 2)):
        reps = 30000; e = mp.power(n, d, s, 0.05, sd); g = sim(n, d, s, sd, 0.05, reps, 7 + sd)
        se = (e * (1 - e) / reps) ** 0.5
        bad += check("simulation n=%d d=%.1f s=%.1f sided=%d: exact %.4f vs sim %.4f (within 4 SE = %.4f)" % (n, d, s, sd, e, g, 4 * se), abs(e - g) < 4 * se + 1e-9)
elif which == "mde":
    for sd, fam in ((1, 1), (2, 1), (2, 2)):
        x = mp.mde(28, 0.4, 0.05, sd, 0.8, fam); a = 0.05 / fam
        s_hi = mp.s_from_delta(0.4, x); s_lo = mp.s_from_delta(0.4, x - 0.01)
        bad += check("mde sided=%d family=%d: %.3f reaches 80%%, 0.01 less does not" % (sd, fam, x), mp.power(28, .4, s_hi, a, sd) >= 0.8 and mp.power(28, .4, s_lo, a, sd) < 0.8)
    bad += check("n=28 d=0.1: unreachable (None) even at split 1", mp.mde(28, 0.1, 0.05, 1, 0.8, 1) is None)
    m1 = mp.mde(28, 0.4, 0.05, 2, 0.8, 1); m2 = mp.mde(28, 0.4, 0.05, 2, 0.8, 2)
    bad += check("Holm K=2 needs a larger effect than uncorrected (%.3f > %.3f)" % (m2, m1), m2 > m1)
    bad += check("one-sided MDE <= two-sided MDE", mp.mde(28, .4, .05, 1, .8, 1) <= m1)
    f, st = mp.need_n(0.3, mp.s_from_delta(0.3, 0.2), 0.05, 1, 0.8, 1)
    bad += check("need_n: first n=%d reaches 80%% and n-1 does not; stable >= first" % f, mp.power(f, .3, mp.s_from_delta(.3, .2), .05, 1) >= .8 and mp.power(f - 1, .3, mp.s_from_delta(.3, .2), .05, 1) < .8 and st >= f)
sys.exit(1 if bad else 0)
PY
run() { # <label-ignored> <subject> <case>
  local out rc; out="$(python3 -I -B "$tmp/cases.py" "$1" "$2" 2>&1)"; rc=$?
  printf '%s\n' "$out"
  n_ok=$(printf '%s\n' "$out" | grep -c '^ok '); n_bad=$(printf '%s\n' "$out" | grep -c '^FAIL ')
  ok=$((ok + n_ok)); failed=$((failed + n_bad))
  if [[ $rc -ne 0 && $n_bad -eq 0 ]]; then failed=$((failed + 1)); echo "FAIL case $2 crashed rc=$rc"; fi
  return $rc
}
for c in textbook closed sim mde; do run "$subject" "$c"; done
# CLI contract
if [[ "$(python3 -I -B "$subject" power --n 5 --d 1 --split 1)" == "1.000000" ]]; then ok=$((ok + 1)); echo "ok   CLI power --n 5 --d 1 --split 1 -> 1.000000"; else failed=$((failed + 1)); echo "FAIL CLI power"; fi
python3 -I -B "$subject" power --n 5 --d 2 --split 1 >/dev/null 2>&1; rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok + 1)); echo "ok   CLI d=2 -> exit 1"; else failed=$((failed + 1)); echo "FAIL CLI bad d rc=$rc"; fi
python3 -I -B "$subject" table 2>&1 | grep -q "H1b two-sided, Holm" && { ok=$((ok + 1)); echo "ok   CLI table prints the Holm row"; } || { failed=$((failed + 1)); echo "FAIL CLI table"; }
# mutations: each must turn at least one case RED
mutate() { # <name> <sed expr>
  sed "$2" "$subject" >"$tmp/mut-$1.py"
  if cmp -s "$subject" "$tmp/mut-$1.py"; then failed=$((failed + 1)); echo "FAIL mutation $1 did not apply"; return; fi
  local o; o="$(for c in textbook closed sim mde; do python3 -I -B "$tmp/cases.py" "$tmp/mut-$1.py" "$c" 2>&1; done)"
  if printf '%s\n' "$o" | grep -q '^FAIL \|Traceback'; then ok=$((ok + 1)); echo "ok   MUT $1 -> RED"; else failed=$((failed + 1)); echo "FAIL MUT $1 stayed GREEN"; fi
}
mutate ge 's/if p_num < alpha \* tot:/if p_num <= alpha * tot:/'
mutate nodouble 's/p_num = tail if sided == 1 else 2 \* tail/p_num = tail/'
mutate dropn 's/for m in range(1, n + 1):/for m in range(1, n):/'
mutate noholm 's|a = float(_alpha(alpha)) / family$|a = float(_alpha(alpha))|'
echo "$ok ok, $failed failed"; [[ $failed -eq 0 ]]
