#!/usr/bin/env bash
# power-plan-p647-selftest.sh -- proves benchmarks/eval/power_plan_p647.py (the 2026-12-21 held-out power plan): the hand-verified CMH values
# ((8,2) and (5,3): B=13 C=5 D=18, chi2 = 64/18 = 3.556, exact p = 25232/262144 = 0.0963), the CMH of the script equals report.mh_paired,
# the generalised sequential DP equals the shipped sequential_mcnemar.dp, closed-form fixed-sample values of the exact sign test (all pairs
# discordant: n=5 cannot reject at .05 (p=2/32), n=6 always does (p=2/64)), the fixed-sample engine against an independent one-look run of the
# DP, the pool (96 tasks, 7 languages, python 37), the run order's language balance, the cost arithmetic (cell USD 0.31, cap 125), the CLI exit codes.
# Mutations (copies of the subject): MUT:chi2 (denominator D -> D+1), MUT:onesided (exact p not doubled), MUT:cell (cell cost 0.31 -> 0.30),
# MUT:istar (rejection threshold uses a one-sided tail), MUT:nofutility (generalised DP ignores futility), MUT:poolcut (the pool reader drops a row): each must go RED. Hermetic: no model, no network, no git.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; values are hand-computed or closed form (see the comments at each case)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
E="$here/benchmarks/eval"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/power-p647.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
cat >"$tmp/cases.py" <<'PY'
import importlib.util, sys
from math import comb
from fractions import Fraction
root, which = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("pp", root + "/power_plan_p647.py"); pp = importlib.util.module_from_spec(spec); spec.loader.exec_module(pp)
def check(label, cond):
    print(("ok   " if cond else "FAIL ") + label)
    return 0 if cond else 1
bad = 0
if which == "cmh":
    B, C, D, chi2, pchi, pex = pp.cmh({"a": (8, 2), "b": (5, 3)})
    bad += check("CMH (8,2)+(5,3): B=13 C=5 D=18", (B, C, D) == (13, 5, 18))
    bad += check("CMH chi2 = 64/18 = 3.556", abs(chi2 - 64 / 18) < 1e-12 and round(chi2, 3) == 3.556)
    bad += check("CMH exact p = 25232/262144 = 0.0963", abs(pex - 25232 / 262144) < 1e-12 and round(pex, 4) == 0.0963)
    # independent exact rational: 2 * P(Bin(18, 1/2) <= 5)
    want = 2 * Fraction(sum(comb(18, i) for i in range(6)), 2 ** 18)
    bad += check("CMH exact p equals the rational 2*P(Bin(18,.5)<=5)", Fraction(pex).limit_denominator(2 ** 18) == want)
    bad += check("one stratum == plain McNemar (sequential pvalue)", abs(pp.cmh({"x": (8, 2)})[5] - pp.sm.pvalue(8, 2)) < 1e-12)
    spec2 = importlib.util.spec_from_file_location("rep", sys.argv[3]); rep = importlib.util.module_from_spec(spec2); spec2.loader.exec_module(rep)
    for st in ({"a": (8, 2), "b": (5, 3)}, {"x": (0, 7), "y": (4, 4), "z": (9, 1)}, {"q": (3, 0)}):
        a, b = pp.cmh(st), rep.mh_paired(st)
        bad += check("script CMH == report.mh_paired on %s" % st, all(abs(u - v) < 1e-12 for u, v in zip(a, b)))
    bad += check("no discordant pair -> p = 1", pp.cmh({"x": (0, 0)})[5] == 1.0)
elif which == "engine":
    for q in (0.3, 0.4, 0.5):
        a, en = pp.sm.dp(q / 2, q / 2)
        r = pp.seq_run(lambda i, q=q: (q / 2, q / 2))
        bad += check("generalised DP == sequential_mcnemar.dp type-I at q=%.1f (%.6f)" % (q, a), abs(a - r["total"]) < 1e-9 and abs(en - r["en"]) < 1e-6)
    a, en = pp.sm.dp(0.3, 0.1)
    r = pp.seq_run(lambda i: (0.3, 0.1))
    bad += check("generalised DP == sequential_mcnemar.dp power and E[n] at (.3,.1): %.4f / %.2f" % (a, en), abs(a - r["total"]) < 1e-9 and abs(en - r["en"]) < 1e-6)
    bad += check("power(q=.4, gap .2) is the note's 0.855", abs(pp.seq_run(lambda i: (0.3, 0.1))["total"] - 0.855) < 0.005)
    r = pp.seq_run(lambda i: (0.15, 0.15))
    bad += check("type-I under H0 q=.3 is <= 0.05", r["total"] <= 0.05)
    # futility changes E[n] only
    nf = pp.seq_run(lambda i: (0.15, 0.15), futility={})
    bad += check("futility lowers E[n] under H0 and leaves a non-binding type-I within 0.05", r["en"] < nf["en"] - 5 and nf["total"] <= 0.05)
elif which == "fixed":
    bad += check("all pairs discordant: n=5 cannot reject (p=2/32 > .05) -> power 0", pp.fixed_power(5, 1.0, 1.0) == 0.0)
    bad += check("all pairs discordant: n=6 always rejects (p=2/64) -> power 1", abs(pp.fixed_power(6, 1.0, 1.0) - 1.0) < 1e-12)
    for n, d, x in ((30, 0.3, 0.15), (60, 0.3, 0.1), (24, 0.4, 0.3)):
        a = pp.fixed_power(n, d, x)
        b = pp.seq_run(lambda i, d=d, x=x: pp.split(d, x), looks=(n,), bounds=(0.05,), futility={})["total"]
        bad += check("fixed_power(%d, %.1f, %.2f) = %.5f equals the one-look DP %.5f" % (n, d, x, a, b), abs(a - b) < 1e-9)
    bad += check("size under H0 is positive and <= .05 (exact test is conservative)", 0 < pp.fixed_power(40, 0.3, 0.0) <= 0.05)
    bad += check("power grows with the gap", pp.fixed_power(100, 0.3, 0.05) < pp.fixed_power(100, 0.3, 0.10) < pp.fixed_power(100, 0.3, 0.15))
    f, s = pp.fixed_need(0.3, 0.15)
    bad += check("n needed for skill vs superpowers at D=.30 is 112 (stable), and 80%% holds there: %s" % ((f, s),), s == 112 and pp.fixed_power(112, 0.3, 0.15) >= 0.8 > pp.fixed_power(111, 0.3, 0.15))
elif which == "pool":
    pool = pp.read_pool()
    bad += check("the pool has 96 distinct tasks", len(pool) == 96 and len({(r[1], r[2]) for r in pool}) == 96)
    lg = pp.counts(pool, 3)
    bad += check("languages: python 37, go 16, markdown 16, sql 12, yaml 8, rust 6, node 1", lg == {"go": 16, "markdown": 16, "node": 1, "python": 37, "rust": 6, "sql": 12, "yaml": 8})
    fm = pp.counts(pool, 1)
    bad += check("10 families summing to 96", len(fm) == 10 and sum(fm.values()) == 96 and fm["prod-architect"] == 16 and fm["prod-implement"] == 16)
    o = pp.run_order(pool)
    bad += check("run order is a permutation of the pool", sorted(r[2] for r in o) == sorted(r[2] for r in pool))
    for k in (25, 50, 75, 96):
        pre = pp.counts(o[:k], 3)
        okk = all(abs(pre.get(l, 0) - c * k / 96) <= 1.0 for l, c in lg.items())
        bad += check("every language within one task of its share in the first %d" % k, okk)
elif which == "cost":
    bad += check("cell USD 0.31 and cap USD 125", pp.CELL_USD == 0.31 and pp.CAP_USD == 125.0)
    bad += check("100 pairs x 2 arms = USD 62.00", abs(pp.usd(100, 2) - 62.0) < 1e-9)
    bad += check("96 pairs x 2 arms = USD 59.52 fits the cap", abs(pp.usd(96, 2) - 59.52) < 1e-9 and pp.usd(96, 2) <= pp.CAP_USD)
    bad += check("112 pairs x 2 arms = USD 69.44; 249 pairs = USD 154.38 exceeds the cap", abs(pp.usd(112, 2) - 69.44) < 1e-9 and pp.usd(249, 2) > pp.CAP_USD)
    bad += check("96 pairs x 4 arms = USD 119.04", abs(pp.usd(96, 4) - 119.04) < 1e-9)
sys.exit(1 if bad else 0)
PY
cases="cmh engine fixed pool cost"
run() { # <root> <case> <label>
  local out rc; out="$(python3 -I -B "$tmp/cases.py" "$1" "$2" "$E/report.py" 2>&1)"; rc=$?
  printf '%s\n' "$out" | while IFS= read -r l; do echo "$l"; done
  # count the group's INDIVIDUAL checks (its "ok   " / "FAIL " lines), so the summary is the number of checks executed, not of groups
  local n_ok n_fail; n_ok="$(printf '%s\n' "$out" | grep -c '^ok   ')"; n_fail="$(printf '%s\n' "$out" | grep -c '^FAIL ')"
  ok=$((ok + n_ok)); failed=$((failed + n_fail))
  # a group that exits non-zero without a FAIL line (crash, Traceback) is still one failure
  if [[ $rc -ne 0 && $n_fail -eq 0 ]]; then failed=$((failed + 1)); echo "FAIL case group $2 (rc=$rc)"; fi
}
for c in $cases; do run "$E" "$c"; done
python3 -I -B "$E/power_plan_p647.py" --check >"$tmp/chk.out" 2>&1; rc=$?
[[ $rc -eq 0 && "$(cat "$tmp/chk.out")" == *"--check: ok"* ]] && { ok=$((ok + 1)); echo "ok   CLI --check -> 0"; } || { failed=$((failed + 1)); echo "FAIL CLI --check rc=$rc"; }
python3 -I -B "$E/power_plan_p647.py" nonsense >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && { ok=$((ok + 1)); echo "ok   CLI bad usage -> exit 2"; } || { failed=$((failed + 1)); echo "FAIL CLI bad usage rc=$rc"; }
n="$(python3 -I -B "$E/power_plan_p647.py" order | wc -l | tr -d ' ')"
[[ "$n" == 96 ]] && { ok=$((ok + 1)); echo "ok   CLI order prints 96 tasks"; } || { failed=$((failed + 1)); echo "FAIL CLI order prints $n"; }
# mutations: copies of the subject in their own dir (it loads its siblings by path); each must turn at least one group (or --check) RED
mutate() { # <name> <sed expr>
  local d="$tmp/mut-$1"; mkdir -p "$d"
  cp "$E/sequential_mcnemar.py" "$E/power-p647-pool.tsv" "$d/"
  sed "$2" "$E/power_plan_p647.py" >"$d/power_plan_p647.py"
  if cmp -s "$E/power_plan_p647.py" "$d/power_plan_p647.py"; then failed=$((failed + 1)); echo "FAIL mutation $1 did not apply"; return; fi
  local o; o="$(for c in $cases; do python3 -I -B "$tmp/cases.py" "$d" "$c" "$E/report.py" 2>&1; done; python3 -I -B "$d/power_plan_p647.py" --check 2>&1 || echo "FAIL design-check")"
  if grep -q '^FAIL \|Traceback\|MISMATCH' <<<"$o"; then ok=$((ok + 1)); echo "ok   MUT $1 -> RED"; else failed=$((failed + 1)); echo "FAIL MUT $1 stayed GREEN"; fi
}
mutate chi2 's|chi2 = (B - C) \*\* 2 / D$|chi2 = (B - C) ** 2 / (D + 1)|'
mutate onesided 's|p_exact = min(1.0, 2.0 \* sum|p_exact = min(1.0, 1.0 * sum|'
mutate cell 's|^CELL_USD = 0.31|CELL_USD = 0.30|'
mutate istar 's|if 2 \* cum \* alpha\[1\] <= alpha\[0\] \* 2 \*\* m:|if 1 * cum * alpha[1] <= alpha[0] * 2 ** m:|'
mutate nofutility 's|elif n in futility and w - l <= futility\[n\]:|elif False and w - l <= futility[n]:|'
mutate poolcut 's|        out.append((sha, fam, task, lang))|        out.append((sha, fam, task, lang)) if len(out) < 95 else None|'
echo "$ok ok, $failed failed"
[[ $failed -eq 0 ]]
