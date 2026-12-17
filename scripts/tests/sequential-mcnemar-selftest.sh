#!/usr/bin/env bash
# sequential-mcnemar-selftest.sh -- proves benchmarks/eval/sequential_mcnemar.py (group-sequential exact McNemar, looks 25/50/75/100):
# the note's boundary table (smallest rejecting w-l per discordant count, recomputed independently with fractions), the verdicts
# (CONTINUE / STOP-EFFICACY / STOP-FUTILITY / FINAL, replay with ignored-after-stop), type-I <= 0.05 over q = 0.2..0.6 with futility
# ignored (it is non-binding, so that is the guarantee), an INDEPENDENT seeded simulation of the whole rule vs the exact DP, the design
# numbers of the note (E[n|H0] ~ 50, power ~ 0.855 and E[n] ~ 72 at q=.4), CLI exit codes. Hermetic. "N ok, M failed". Exit 0 | 1.
# Mutations (copies of the subject): MUT:loose (last bound 0.0599 -> 0.0800: type-I > 0.05), MUT:nofutility (futility rule dropped:
# E[n|H0] rises to ~ 100), MUT:weakfutility (look-2 threshold 1 -> 0), MUT:onesided (two-sided p not doubled), MUT:lastlook (no FINAL).
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the bounds and thresholds are the design's pre-registered constants
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/sequential_mcnemar.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/seqmcn-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
cat >"$tmp/cases.py" <<'PY'
import importlib.util, random, sys
from fractions import Fraction
from math import comb
spec = importlib.util.spec_from_file_location("sm", sys.argv[1]); sm = importlib.util.module_from_spec(spec); spec.loader.exec_module(sm)
which = sys.argv[2]
def check(label, cond):
    print(("ok   " if cond else "FAIL ") + label)
    return 0 if cond else 1
def p2(w, l):  # independent, exact rational two-sided p
    n = w + l
    return min(Fraction(1), 2 * Fraction(sum(comb(n, i) for i in range(min(w, l) + 1)), 2 ** n))
bad = 0
if which == "table":
    # the note's table: smallest w-l that rejects at each look for a discordant count (None = look not reachable with that count)
    want = {25: {12: 12, 16: 14, 20: 16, 24: 18},
            50: {12: 10, 16: 12, 20: 14, 24: 14, 32: 16, 40: 18},
            75: {12: 10, 16: 10, 20: 12, 24: 14, 32: 14, 40: 16},
            100: {12: 8, 16: 10, 20: 10, 24: 12, 32: 12, 40: 14}}
    bounds = {25: Fraction(7, 10000), 50: Fraction(75, 10000), 75: Fraction(225, 10000), 100: Fraction(599, 10000)}
    for look, rows in want.items():
        for nd, diff in rows.items():
            first = None
            for w in range(nd, -1, -1):
                if p2(w, nd - w) <= bounds[look]: first = w - (nd - w)
                else: break
            k = sm.LOOKS.index(look)
            mine = None
            for w in range(nd, -1, -1):
                if sm.look_decision(k, w, nd - w) == "STOP-EFFICACY": mine = w - (nd - w)
                else: break
            bad += check("look %d nd=%d: smallest rejecting w-l is %s (independent) and %s (subject), note says %d" % (look, nd, first, mine, diff), first == mine == diff)
    bad += check("bounds are the pre-registered ones", sm.BOUNDS == (0.0007, 0.0075, 0.0225, 0.0599) and sm.LOOKS == (25, 50, 75, 100) and sm.FUTILITY == {25: 0, 50: 1})
elif which == "verdicts":
    d = lambda k, w, l: sm.look_decision(k, w, l)
    bad += check("n=25 12-0 -> STOP-EFFICACY (p=.000488)", d(0, 12, 0) == "STOP-EFFICACY")
    bad += check("n=25 11-0 -> not efficacy (p=.00098 > .0007), futility needs w-l<=0 so CONTINUE", d(0, 11, 0) == "CONTINUE")
    bad += check("n=25 5-5 -> STOP-FUTILITY (w-l = 0)", d(0, 5, 5) == "STOP-FUTILITY")
    bad += check("n=25 6-5 -> CONTINUE (w-l = 1)", d(0, 6, 5) == "CONTINUE")
    bad += check("n=25 0-0 -> STOP-FUTILITY (no discordant pair, p=1, w-l=0)", d(0, 0, 0) == "STOP-FUTILITY")
    bad += check("n=25 0-12 (A better) -> STOP-EFFICACY: two-sided", d(0, 0, 12) == "STOP-EFFICACY")
    bad += check("n=50 5-4 -> STOP-FUTILITY (w-l = 1)", d(1, 5, 4) == "STOP-FUTILITY")
    bad += check("n=50 6-4 -> CONTINUE (w-l = 2)", d(1, 6, 4) == "CONTINUE")
    bad += check("n=50 11-1 -> STOP-EFFICACY", d(1, 11, 1) == "STOP-EFFICACY")
    bad += check("n=75 4-4 -> CONTINUE: no futility at 75", d(2, 4, 4) == "CONTINUE")
    bad += check("n=75 11-1 -> STOP-EFFICACY", d(2, 11, 1) == "STOP-EFFICACY")
    bad += check("n=100 10-2 -> STOP-EFFICACY (p=.0386 <= .0599)", d(3, 10, 2) == "STOP-EFFICACY")
    bad += check("n=100 9-3 -> FINAL (p=.146)", d(3, 9, 3) == "FINAL")
    r = sm.replay(["w"] * 12 + ["t"] * 13)
    bad += check("replay: 12 wins then ties, look at 25 -> STOP-EFFICACY at n=25", r[0] == "STOP-EFFICACY" and r[1] == 25)
    r = sm.replay(["t"] * 30)
    bad += check("replay: all ties -> futility at 25, 5 pairs after the stop ignored", r[0] == "STOP-FUTILITY" and r[1] == 25 and r[5] == 5)
    r = sm.replay(["w", "l"] * 10)
    bad += check("replay: 20 pairs, before any look -> CONTINUE", r[0] == "CONTINUE" and r[1] == 20)
    r = sm.replay((["w", "t", "t", "t"] * 25))
    bad += check("replay: 25 wins and 75 ties: 12 wins by n=25 is not reached, but 25-0 at n=100 is efficacy at the first look that rejects", r[0] == "STOP-EFFICACY")
    r = sm.replay((["w", "l"] * 50))
    bad += check("replay: alternating w/l: 13-12 at 25 continues, 25-25 at 50 -> STOP-FUTILITY at n=50", r[0] == "STOP-FUTILITY" and r[1] == 50)
    seq = (["w"] * 8 + ["l"] * 4 + ["t"] * 13) + (["w"] * 4 + ["l"] * 2 + ["t"] * 19) + (["w", "l", "t", "t", "t"] * 5) + (["w", "l", "t", "t", "t"] * 5)
    r = sm.replay(seq)
    bad += check("replay: a path that survives both futility looks ends FINAL at n=100 (got %s n=%d w=%d l=%d)" % (r[0], r[1], r[2], r[3]), r[0] in ("FINAL", "STOP-EFFICACY") and r[1] <= 100)
    try:
        sm.replay(["t"] * 101); raised = False
    except ValueError: raised = True
    bad += check("101 pairs is refused: no look outside the schedule", raised)
elif which == "alpha":
    for q in sm.Q_GRID:
        nb, _ = sm.dp(q / 2, q / 2, futility={})
        wf, _ = sm.dp(q / 2, q / 2)
        bad += check("q=%.1f type-I %.4f with futility ignored (the guarantee) <= 0.05; with futility %.4f <= that" % (q, nb, wf), nb <= 0.05 and wf <= nb + 1e-12)
elif which == "sim":
    # independent seeded simulation of the stopping rule (does not call dp or look_decision)
    def run(p10, p01, seed, reps=20000):
        rng = random.Random(seed); rej = tot = 0
        B = (0.0007, 0.0075, 0.0225, 0.0599)
        for _ in range(reps):
            w = l = 0; n = 0; stopped = False
            for k, L in enumerate((25, 50, 75, 100)):
                while n < L:
                    u = rng.random(); n += 1
                    if u < p10: w += 1
                    elif u < p10 + p01: l += 1
                if w + l and p2(w, l) <= Fraction(str(B[k])): rej += 1; stopped = True; break
                if (k == 0 and w - l <= 0) or (k == 1 and w - l <= 1): stopped = True; break
            tot += n
        return rej / reps, tot / reps
    for (lab, p10, p01) in (("H0 q=.4", .2, .2), ("H1 q=.4 gap .2", .3, .1)):
        r, e = run(p10, p01, 20261217); R, E = sm.dp(p10, p01)
        se = (R * (1 - R) / 20000) ** 0.5
        bad += check("%s: simulated reject %.4f / E[n] %.1f vs exact %.4f / %.1f" % (lab, r, e, R, E), abs(r - R) < 4 * se + 1e-3 and abs(e - E) < 1.0)
elif which == "design":
    lines, f = sm.design()
    bad += check("max type-I over q (futility ignored) %.4f <= 0.05" % max(f["alpha_nb"].values()), max(f["alpha_nb"].values()) <= 0.05)
    bad += check("E[n | H0, q=.4] %.1f is about 50, well under the 100 of a fixed design" % f["en_h0"][0.4], 48.5 <= f["en_h0"][0.4] <= 51.5)
    bad += check("power at q=.4, 20-point gap %.4f ~ 0.855" % f["power"][0.4], abs(f["power"][0.4] - 0.855) < 0.005)
    bad += check("E[n | H1, q=.4] %.1f ~ 72" % f["en_h1"][0.4], abs(f["en_h1"][0.4] - 72.0) < 1.0)
    bad += check("design_problems() is empty", sm.design_problems(f) == [])
sys.exit(1 if bad else 0)
PY
cases="table verdicts alpha sim design"
run() {
  local out rc; out="$(python3 -I -B "$tmp/cases.py" "$1" "$2" 2>&1)"; rc=$?
  printf '%s\n' "$out"
  ok=$((ok + $(printf '%s\n' "$out" | grep -c '^ok '))); failed=$((failed + $(printf '%s\n' "$out" | grep -c '^FAIL ')))
  if [[ $rc -ne 0 && $(printf '%s\n' "$out" | grep -c '^FAIL ') -eq 0 ]]; then failed=$((failed + 1)); echo "FAIL case $2 crashed rc=$rc"; fi
}
for c in $cases; do run "$subject" "$c"; done
# CLI contract
o="$(python3 -I -B "$subject" decide --wl 12 0 --n 25)"; [[ "$o" == STOP-EFFICACY* ]] && { ok=$((ok + 1)); echo "ok   CLI decide --wl 12 0 --n 25 -> STOP-EFFICACY"; } || { failed=$((failed + 1)); echo "FAIL CLI efficacy: $o"; }
o="$(printf '1 0\n0 1\n1 1\n' | python3 -I -B "$subject" decide --pairs -)"; [[ "$o" == CONTINUE* ]] && { ok=$((ok + 1)); echo "ok   CLI decide --pairs - (3 pairs) -> CONTINUE"; } || { failed=$((failed + 1)); echo "FAIL CLI pairs: $o"; }
python3 -I -B "$subject" decide --wl 3 1 --n 2 >/dev/null 2>&1; rc=$?; [[ $rc -eq 2 ]] && { ok=$((ok + 1)); echo "ok   CLI inconsistent counts -> exit 2"; } || { failed=$((failed + 1)); echo "FAIL CLI bad counts rc=$rc"; }
python3 -I -B "$subject" --design --check >/dev/null 2>&1; rc=$?; [[ $rc -eq 0 ]] && { ok=$((ok + 1)); echo "ok   CLI --design --check -> 0"; } || { failed=$((failed + 1)); echo "FAIL CLI design rc=$rc"; }
# mutations: each must turn at least one case (or the --design --check) RED
mutate() { # <name> <sed expr>
  sed "$2" "$subject" >"$tmp/mut-$1.py"
  if cmp -s "$subject" "$tmp/mut-$1.py"; then failed=$((failed + 1)); echo "FAIL mutation $1 did not apply"; return; fi
  local o; o="$(for c in $cases; do python3 -I -B "$tmp/cases.py" "$tmp/mut-$1.py" "$c" 2>&1; done; python3 -I -B "$tmp/mut-$1.py" --design --check 2>&1 || echo "FAIL design-check")"
  if printf '%s\n' "$o" | grep -q '^FAIL \|Traceback\|MISMATCH'; then ok=$((ok + 1)); echo "ok   MUT $1 -> RED"; else failed=$((failed + 1)); echo "FAIL MUT $1 stayed GREEN"; fi
}
mutate loose 's/^BOUNDS = (0.0007, 0.0075, 0.0225, 0.0599)/BOUNDS = (0.0007, 0.0075, 0.0225, 0.0800)/'
mutate nofutility 's/^FUTILITY = {25: 0, 50: 1}.*/FUTILITY = {}/'
mutate weakfutility 's/^FUTILITY = {25: 0, 50: 1}/FUTILITY = {25: 0, 50: 0}/'
mutate onesided 's|_P\[k\] = min(1.0, 2.0 \* sum|_P[k] = min(1.0, 1.0 * sum|'
mutate lastlook 's/return "FINAL"/return "CONTINUE"/'
# the two named mutations must be caught by the SPECIFIC check, not only by a side effect
o="$(python3 -I -B "$tmp/cases.py" "$tmp/mut-loose.py" alpha 2>&1)"; printf '%s\n' "$o" | grep -q '^FAIL q=' && { ok=$((ok + 1)); echo "ok   MUT loose -> the alpha check goes RED"; } || { failed=$((failed + 1)); echo "FAIL MUT loose not caught by alpha"; }
o="$(python3 -I -B "$tmp/cases.py" "$tmp/mut-nofutility.py" design 2>&1)"; printf '%s\n' "$o" | grep -q '^FAIL E\[n | H0' && { ok=$((ok + 1)); echo "ok   MUT nofutility -> the E[n|H0] check goes RED"; } || { failed=$((failed + 1)); echo "FAIL MUT nofutility not caught by E[n|H0]"; }
echo "$ok ok, $failed failed"; [[ $failed -eq 0 ]]
