#!/usr/bin/env bash
# shard-model-selftest.sh -- the ONE shard wall-time model (scripts/shard-model.py, benchmarks/shard-model.tsv):
#   shard_wall = a * sum(weights) + b * max(weight) + c
# Cases: synthetic CI data with KNOWN coefficients is recovered by `fit`; a held-out run is predicted within the fit's error; `predict` over a hand
# plan gives the hand-computed seconds; `check` is red over the budget and green under it; the committed model parses and the committed plan at 32
# shards passes `check`; mutations (drop the overhead term, drop the tail term, ignore the budget) each turn a case RED.
# Usage: shard-model-selftest.sh      (hermetic: no network; the gh-backed `fetch` is not run)
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
# provenance: candidate; ttl: 2027-06-30; pinning: false
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
sm=$here/scripts/shard-model.py
tmp=$(mktemp -d "${TMPDIR:-/tmp}/shard-model.XXXXXX") || exit 2
trap 'rm -rf -- "$tmp"' EXIT
ok=0 bad=0
check() { if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok   $1"; else bad=$((bad + 1)); echo "FAIL $1 -- want [$2] got [$3]"; fi; }
py() { python3 -I -B "$@"; }
# p693 guard: a mutant that does not byte-compile, or that dies on the plain hand fixture (a crash, not a degraded model), is a suite FAIL and never
# "caught": a crash also prints nothing / differs / counts 0, which every negative check below would call RED.
_pm() { local f="$1"; python3 -I -B -m py_compile "$f" 2>/dev/null && { out=$(py "$f" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" 2>&1) && [ -n "$out" ] && ! grep -q Traceback <<<"$out"; } && return 0
  echo "FAIL mutation guard: $(basename "$f") does not compile or crashes on the hand fixture - not counted as caught"; echo "shard-model-selftest: $ok ok, $((bad+1)) failed"; exit 1; }
# p693 positive assertion: the EXACT degraded outcome of the mutant, measured by running it; a miss FAILs the suite before MUTATION-RED can print.
_pa() { if [ "${PA_MEASURE:-}" = 1 ]; then echo "PA[$1]=[$3]"; ok=$((ok + 1)); return 0; fi
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok   mutant outcome: $1"; return 0; fi
  echo "FAIL mutation guard: $1 -- the mutant's degraded outcome is not the expected one (want [$2] got [$3]) - not counted as caught"; echo "shard-model-selftest: $ok ok, $((bad+1)) failed"; exit 1; }

# ---- synthetic CI data: 6 runs x 8 shards, wall = 0.25 * sum + 0.5 * max + 30 EXACTLY (known coefficients) ----
gen() { # gen DIR NRUNS [NOISE]: NOISE = a deterministic +-NOISE s wobble per shard job (0 = exact)
  py - "$1" "$2" "${3:-0}" <<'PY'
import json, os, sys, datetime
root, nruns, noise = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
t0 = datetime.datetime(2026, 12, 1, 10, 0, 0)
f = lambda t: t.strftime("%Y-%m-%dT%H:%M:%SZ")
for r in range(nruns):
    d = os.path.join(root, str(1000 + r)); os.makedirs(d)
    jobs = []
    for sh in range(8):
        # shard sh: suites of seconds 4+sh, 9, 3*(sh%4)+2, 7 (sums and maxima differ across shards, so the 3 coefficients are determined)
        su = {"s%d/a" % sh: 4 + 3 * sh, "s%d/b" % sh: 9 + (sh % 3) * 11, "s%d/c" % sh: 3 * (sh % 4) + 2, "s%d/d" % sh: 7 + (sh * sh) % 5}
        wall = 0.25 * sum(su.values()) + 0.5 * max(su.values()) + 30 + (((r * 7 + sh * 3) % (2 * noise + 1)) - noise if noise else 0)
        with open(os.path.join(d, "results-%d.tsv" % sh), "w") as fh:
            for k, v in su.items():
                fh.write("\t".join(["v3", "selftest:" + k, "bash " + k, "0", str(int(v * 1000))] + ["x"] * 9) + "\n")
        jobs.append({"n": "selftests (shard %d)" % sh, "s": f(t0), "c": f(t0 + datetime.timedelta(seconds=wall))})
    with open(os.path.join(d, "jobs.jsonl"), "w") as fh:
        fh.write("\n".join(json.dumps(j) for j in jobs) + "\n")
PY
}
gen "$tmp/runs" 6
fit_out=$(py "$sm" fit "$tmp/runs" 2>&1); rc=$?
coef=$(printf '%s' "$fit_out" | sed -n 's/^fit on .*: a=\([0-9.-]*\) b=\([0-9.-]*\) c=\([0-9.-]*\)$/\1 \2 \3/p')
check "fit: exit 0 on synthetic data" 0 "$rc"
check "fit: the known coefficients a=0.25 b=0.50 c=30 are recovered (job walls are whole seconds: within 0.05, 1.0)" "ok" "$(py -c 'import sys; a,b,c=map(float,sys.argv[1:4]); print("ok" if abs(a-0.25)<0.05 and abs(b-0.5)<0.05 and abs(c-30)<1.0 else "off %s %s %s"%(a,b,c))' $coef)"
ho=$(py "$sm" fit "$tmp/runs" --holdout 2 2>&1)
check "fit --holdout: the held-out runs are reported with predicted and measured maxima" 1 "$(grep -c '^HELD-OUT 2 run(s): .*predicted max .* vs measured max' <<<"$ho")"
check "fit --holdout: the held-out p90 error is within 2 s on exact data (the fit's own error bound)" "ok" "$(printf '%s' "$ho" | sed -n 's/^HELD-OUT .*abs error mean [0-9.]* s, p90 \([0-9.]*\) s.*/\1/p' | py -c 'import sys; print("ok" if float(sys.stdin.read())<2 else "wide")')"
printf '%s\n' "$fit_out" > "$tmp/fit.out"
py "$sm" fit "$tmp/runs" --write "$tmp/model.tsv" >/dev/null 2>&1
check "fit --write: the model file carries every key" "a b c err_p90 err_max n budget" "$(grep -v '^#' "$tmp/model.tsv" | cut -f1 | tr '\n' ' ' | sed 's/ $//')"

# ---- held-out, noisy data: 10 runs with a +-6 s wobble; fit on 7, predict the 3 unseen: predicted max and p90 land within twice the fit's own max error of the measured ----
gen "$tmp/noisy" 10 6
ho=$(py "$sm" fit "$tmp/noisy" --holdout 3 2>&1)
err_max=$(printf '%s' "$ho" | sed -n 's/^in-sample abs error: .*max \([0-9.]*\) s$/\1/p')
verdict=$(printf '%s' "$ho" | py -c '
import re, sys
t = sys.stdin.read(); em = 2 * float(sys.argv[1])
m = re.search(r"predicted max ([0-9.]+) vs measured max ([0-9.]+); predicted p90 ([0-9.]+) vs measured p90 ([0-9.]+)", t)
pm, mm, pp, mp = map(float, m.groups())
print("within" if abs(pm - mm) <= em and abs(pp - mp) <= em else "off %s" % (m.groups(),))' "$err_max")
check "held-out noisy runs: predicted max and p90 are within twice the fit's max error (2 x $err_max s: the max of a sample is an extreme) of the measured" within "$verdict"

# ---- predict / check on a hand plan: shard 0 = {40, 20} -> 0.25*60 + 0.5*40 + 30 = 65; shard 1 = {10, 10, 10} -> 7.5 + 5 + 30 = 42.5 ----
printf '# m\na\t0.25\nb\t0.5\nc\t30\nerr_p90\t5\nerr_max\t9\nn\t10\nbudget\t110\n' > "$tmp/hand.model"
printf 'x/big.sh\t40\nx/mid.sh\t20\nx/t1.sh\t10\nx/t2.sh\t10\nx/t3.sh\t10\n' > "$tmp/hand.weights"
printf '0\tx/big.sh\n0\tx/mid.sh\n1\tx/t1.sh\n1\tx/t2.sh\n1\tx/t3.sh\n' > "$tmp/hand.plan"
pr() { py "${1:-$sm}" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" 2>&1; }
check "predict: shard 0 {40,20} is 65.0 s and shard 1 {10,10,10} is 42.5 s (a*sum + b*max + c)" "0	60	40	65.0 1	30	10	42.5" "$(pr | sed -n '1,2p' | tr '\n' ' ' | sed 's/ $//')"
check "predict: the summary line names the max (65.0), p90 and the budget" "max	65.0	p90	65.0	budget	110	err_p90	5.0" "$(pr | tail -n 1)"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" >"$tmp/c.out" 2>&1; rc=$?
check "check: 65 <= 110 is green (exit 0)" 0 "$rc"
sed 's/^budget.*/budget\t64/' "$tmp/hand.model" > "$tmp/tight.model"
printf '*suite\t60\n' > "$tmp/nodebt.tsv"; printf '*suite\t60\nx/big.sh\t40\tdebt\n' > "$tmp/debt.tsv"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/tight.model" --debt "$tmp/nodebt.tsv" >"$tmp/c.out" 2>&1; rc=$?
check "check: a shard predicted at 65 s over a 64 s budget is red (exit 1) and names shard 0" "1 1" "$rc $(grep -c '^FAIL shard 0: predicted 65 s > budget 64 s (sum 60, longest suite 40; fit error p90 5 s)' "$tmp/c.out")"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/tight.model" --debt "$tmp/debt.tsv" >"$tmp/c.out" 2>&1; rc=$?
check "check: the same shard holding a suite with a time-budget row is DEBT, printed, exit 0" "0 1" "$rc $(grep -c '^DEBT shard 0: .* -- holds x/big.sh' "$tmp/c.out")"
printf '0\tx/nope.sh\n' > "$tmp/unk.plan"
py "$sm" check "$tmp/unk.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" >/dev/null 2>&1; rc=$?
check "check: a suite with no weight row is exit 2 (nothing checked, never a pass)" 2 "$rc"
printf '' > "$tmp/empty.plan"
py "$sm" check "$tmp/empty.plan" --model "$tmp/hand.model" >/dev/null 2>&1; rc=$?
check "check: an empty plan is exit 2" 2 "$rc"
printf '0\tx/big.sh\n0\tx/mid.sh\n' | py "$sm" check - --weights "$tmp/hand.weights" --model "$tmp/hand.model" >/dev/null 2>&1; rc=$?
check "check: the plan can come on stdin (the make target pipes the planner into it)" 0 "$rc"

# ---- the committed artefacts: the model parses, and the REAL plan at 32 shards passes the check ----
check "committed model: benchmarks/shard-model.tsv has every key and a budget of 110" "110" "$(py "$sm" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$here/benchmarks/shard-model.tsv" 2>&1 | tail -n 1 | cut -f6)"
bash "$here/scripts/evidence-record.sh" --shard-plan 32 > "$tmp/real.plan" 2>/dev/null
out=$(py "$sm" check "$tmp/real.plan" 2>&1); rc=$?
check "committed plan: evidence-record.sh --shard-plan 32 predicted by the committed model: no shard over the budget except time-budget debt ($(printf '%s' "$out" | tail -n 1))" 0 "$rc"
check "committed plan: all 32 shards are predicted (the planner and the model see the same bins)" 32 "$(py "$sm" predict "$tmp/real.plan" | grep -c '^[0-9]')"

# ---- the PLANNER uses the model: a scratch tree of six fake suites (weights a20 b18 c3 d3 e3 f3), N=2, model a=0.2 b=1.0 ----
# plain LPT (no model file):   {a d f} 26 | {b c e} 24 -> predicted max 0.2*26 + 20 = 25.2
# model-aware (the model file): {a} | {b c d e f}        -> predicted max max(0.2*20 + 20, 0.2*30 + 18) = 24: the heavy suite is alone, the light ones share
B="$tmp/repo"; mkdir -p "$B/scripts/tests" "$B/benchmarks" "$B/gates"; printf '#!/usr/bin/env bash\nexit 0\n' > "$B/gates/agg.sh"
cp "$here/scripts/run-once.sh" "$B/scripts/run-once.sh"
R_GATES='  "probe-selftests|bash gates/agg.sh"' R_SUITE_GLOBS="  'scripts/tests/*-selftest.sh'" R_SUITE_TEMPLATE='' R_SUITE_REQUIRED='' R_PRE_IDS='' R_POST_IDS='' R_AGG_IDS='probe-selftests' \
awk '
  /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("; t = ENVIRON["R_" n]; if (t != "") print t; print ")"; skip = 1; next }
  skip { if ($0 ~ /^\)/) skip = 0; next }
  /^(PRE_IDS|POST_IDS|AGG_IDS)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=(" ENVIRON["R_" n] ")"; next }
  { print }' "$here/scripts/evidence-record.sh" > "$B/scripts/evidence-record.sh"
for x in a b c d e f; do printf '#!/usr/bin/env bash\nexit 0\n' > "$B/scripts/tests/$x-selftest.sh"; done
printf 'scripts/tests/a-selftest.sh\t20\nscripts/tests/b-selftest.sh\t18\nscripts/tests/c-selftest.sh\t3\nscripts/tests/d-selftest.sh\t3\nscripts/tests/e-selftest.sh\t3\nscripts/tests/f-selftest.sh\t3\n' > "$B/benchmarks/selftest-weights.tsv"
git -C "$B" init -q . && git -C "$B" add -A && git -C "$B" -c user.email=t@t -c user.name=t commit -q -m base
shape() { (cd "$B" && bash scripts/evidence-record.sh --shard-plan 2 2>&1 | awk -F'\t' 'BEGIN { prev = "x" } { printf "%s%s", ($1 == prev ? " " : (NR > 1 ? " | " : "")), substr($2, 15, 1); prev = $1 } END { print "" }'); }
check "planner without a model file is the plain LPT: a d f | b c e" "a d f | b c e" "$(shape)"
printf 'a\t0.2\nb\t1.0\nc\t10\nerr_p90\t5\nerr_max\t9\nn\t10\nbudget\t110\n' > "$B/benchmarks/shard-model.tsv"
check "planner with the model packs by the model: a | b c d e f (the heavy suite alone)" "a | b c d e f" "$(shape)"
(cd "$B" && bash scripts/evidence-record.sh --shard-plan 2 > "$tmp/m.plan" 2>/dev/null)
(cd "$B" && mv benchmarks/shard-model.tsv "$tmp/m.model" && bash scripts/evidence-record.sh --shard-plan 2 > "$tmp/p.plan" 2>/dev/null; mv "$tmp/m.model" benchmarks/shard-model.tsv)
pm=$(py "$sm" predict "$tmp/m.plan" --weights "$B/benchmarks/selftest-weights.tsv" --model "$B/benchmarks/shard-model.tsv" | tail -n 1 | cut -f2)
pp=$(py "$sm" predict "$tmp/p.plan" --weights "$B/benchmarks/selftest-weights.tsv" --model "$B/benchmarks/shard-model.tsv" | tail -n 1 | cut -f2)
check "planner: the model-aware plan's predicted max (34.0) is below the plain plan's (35.2) under the same model (c = 10)" "34.0 35.2" "$pm $pp"
sed 's/^b\t1.0$/b\t-1/' "$B/benchmarks/shard-model.tsv" > "$tmp/bad.model"; cp "$tmp/bad.model" "$B/benchmarks/shard-model.tsv"
check "planner: an invalid model (b < 0) is ignored, never trusted: the plain plan a d f | b c e" "a d f | b c e" "$(shape)"

# ---- Makefile wiring: shard-plan-check prices CI's shard count, never eval-live's N ----
ci_shards=$(sed -n 's/^ *EVIDENCE_SHARDS: *"\([0-9][0-9]*\)".*/\1/p' "$here/.github/workflows/pr.yaml" | head -n 1)
plan_n() { make -n -C "$here" ${2:+-f "$2"} shard-plan-check N=3 2>&1 | sed -n 's/.*--shard-plan \([0-9][0-9]*\).*/\1/p' | head -n 1; }
check "make: pr.yaml carries a numeric EVIDENCE_SHARDS" yes "$([ -n "$ci_shards" ] && echo yes || echo no)"
check "make: shard-plan-check plans pr.yaml's EVIDENCE_SHARDS ($ci_shards) even with N=3 on the command line" "$ci_shards" "$(plan_n)"
sed 's/--shard-plan \$(SHARDS)/--shard-plan $(or $(N),32)/; $a\
N ?= 3' "$here/Makefile" > "$tmp/Makefile.mut"
_o=$ok
check "mutation: shard-plan-check reading \$(N) (N ?= 3) plans 3 shards, not CI's -> RED" 3 "$(plan_n x "$tmp/Makefile.mut")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: plan-reads-N"

# ---- the extrapolation guard (p305): a model fitted at one shard count N does not hold at another (32-shard fit: 108 s predicted at 16, 244 s measured) ----
sed 's/^# m$/# m\n# fitted-shards: 32..32/' "$tmp/hand.model" > "$tmp/ranged.model"
guard_rc() { py "${1:-$sm}" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/ranged.model" ${2:-} 2>"$tmp/g.err" >"$tmp/g.out"; echo $?; }
check "guard: a plan of 2 shards against a model fitted on 32..32 prints a loud EXTRAPOLATION warning on stderr and still predicts (exit 0)" "0 1 3" "$(guard_rc) $(grep -c '^WARNING shard-model: EXTRAPOLATION: the plan has 2 shards but the model was fitted on 32..32 shards' "$tmp/g.err") $(wc -l < "$tmp/g.out" | tr -d ' ')"
check "guard: --strict refuses it (exit 2) and prints no prediction" "2 0" "$(guard_rc "$sm" --strict) $(wc -l < "$tmp/g.out" | tr -d ' ')"
sed 's/^# fitted-shards: 32..32$/# fitted-shards: 2..2/' "$tmp/ranged.model" > "$tmp/in.model"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/in.model" --strict >"$tmp/g.out" 2>"$tmp/g.err"; rc=$?
check "guard: a plan inside the fitted range (2..2) gives no warning, even with --strict (exit 0)" "0 0" "$rc $(grep -c WARNING "$tmp/g.err")"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" --strict >"$tmp/g.out" 2>"$tmp/g.err"; rc=$?
check "guard: a model without a range line is not guarded (exit 0, no warning)" "0 0" "$rc $(grep -c WARNING "$tmp/g.err")"
py "$sm" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/ranged.model" >"$tmp/g.out" 2>"$tmp/g.err"; rc=$?
check "guard: check warns too (exit 0, the warning on stderr)" "0 1" "$rc $(grep -c EXTRAPOLATION "$tmp/g.err")"
py "$sm" fit "$tmp/runs" --write "$tmp/model8.tsv" >/dev/null 2>&1
check "fit --write: records the shard counts it saw (6 runs of 8 shards -> 8..8) as a comment line" "# fitted-shards: 8..8" "$(grep '^# fitted-shards' "$tmp/model8.tsv")"
check "committed model: carries a fitted-shards range line (the guard is armed on the real model)" 1 "$(grep -c '^# fitted-shards: [0-9]*\.\.[0-9]*$' "$here/benchmarks/shard-model.tsv")"
bash "$here/scripts/evidence-record.sh" --shard-plan 16 2>/dev/null | py "$sm" predict - 2>"$tmp/g.err" >/dev/null
check "guard on the REAL model: the 16-shard plan warns (the model was fitted at 32)" 1 "$(grep -c EXTRAPOLATION "$tmp/g.err")"
check "guard on the REAL model: the 32-shard plan does not warn" 0 "$(py "$sm" predict "$tmp/real.plan" 2>&1 >/dev/null | grep -c WARNING)"

# ---- mutations: break the model, the same cases must go RED ----
mut() { # mut NAME SED-EXPR  -> prints RED when the pr() case differs from the good run
  sed "$2" "$sm" > "$tmp/mut-$1.py"
  if cmp -s "$sm" "$tmp/mut-$1.py"; then echo "NOOP"; return; fi
  python3 -I -B -m py_compile "$tmp/mut-$1.py" 2>/dev/null || { echo PARSEFAIL; return; }
  pr "$tmp/mut-$1.py" >/dev/null && { prt="$(pr "$tmp/mut-$1.py")"; ! grep -q Traceback <<<"$prt"; } || { echo CRASH; return; }
  [ "$(pr "$tmp/mut-$1.py" | sed -n '1,2p' | tr '\n' ' ')" != "$(pr | sed -n '1,2p' | tr '\n' ' ')" ] && echo RED || echo GREEN
}
_o=$ok
check "mutation: dropping the overhead term (+ c) makes predict RED" RED "$(mut overhead 's/ + model\["c"\]$/ + 0/')"
_pa overhead "0	60	40	35.0 1	30	10	12.5 " "$(pr "$tmp/mut-overhead.py" | sed -n "1,2p" | tr "\n" " ")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: drop-overhead"
_o=$ok
check "mutation: dropping the tail term (b * max) makes predict RED" RED "$(mut tail 's/ + model\["b"\] \* max(ws)//')"
_pa tail "0	60	40	45.0 1	30	10	37.5 " "$(pr "$tmp/mut-tail.py" | sed -n "1,2p" | tr "\n" " ")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: drop-tail"
_o=$ok
check "mutation: dropping the sum term makes predict RED" RED "$(mut sum 's/return model\["a"\] \* sum(ws) + /return /')"
_pa sum "0	60	40	50.0 1	30	10	37.5 " "$(pr "$tmp/mut-sum.py" | sed -n "1,2p" | tr "\n" " ")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: drop-sum"
sed 's/if bad:/if False:/' "$sm" > "$tmp/mut-budget.py"
py "$tmp/mut-budget.py" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/tight.model" --debt "$tmp/nodebt.tsv" >/dev/null 2>&1; rc=$?
_o=$ok
check "mutation: a check that ignores the budget passes the tight model (exit 0), the real one is exit 1 -> RED" 0 "$rc"
_pa budget "FAIL shard 0: predicted 65 s > budget 64 s (sum 60, longest suite 40; fit error p90 5 s)|ok: largest predicted shard 65 s, p90 65 s, 1 of 2 shards over 64 s are time-budget debt (fit error p90 5 s)|" "$(py "$tmp/mut-budget.py" check "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/tight.model" --debt "$tmp/nodebt.tsv" 2>&1 | tr "\n" "|")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: check-ignores-budget"
sed 's/ + model\["c"\]$/ + 0/' "$sm" > "$tmp/mut-fitc.py"
printf '0\tx/big.sh\n' > "$tmp/one.plan"
_pm "$tmp/mut-fitc.py"
_o=$ok
check "mutation: the overhead-less model under-predicts the real plan (check would pass what the good model fails)" "differs" "$([ "$(py "$tmp/mut-fitc.py" predict "$tmp/real.plan" --weights "$here/benchmarks/selftest-weights.tsv" --model "$here/benchmarks/shard-model.tsv" | tail -n 1 | cut -f2)" != "$(py "$sm" predict "$tmp/real.plan" | tail -n 1 | cut -f2)" ] && echo differs || echo same)"
_pa fitc "differs" "$(m=$(py "$tmp/mut-fitc.py" predict "$tmp/real.plan" --weights "$here/benchmarks/selftest-weights.tsv" --model "$here/benchmarks/shard-model.tsv" 2>&1 | tail -n 1 | cut -f2); r=$(py "$sm" predict "$tmp/real.plan" --weights "$here/benchmarks/selftest-weights.tsv" --model "$here/benchmarks/shard-model.tsv" | tail -n 1 | cut -f2); grep -qE '^[0-9]+\.[0-9]$' <<<"$m" && [ "$m" != "$r" ] && echo differs)"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: overhead-less-underpredicts"

sed 's/^    if "n_min" not in model or n_shards == 0:$/    if True:/' "$sm" > "$tmp/mut-guard.py"
cmp -s "$sm" "$tmp/mut-guard.py" && check "mutation: guard sed is a NOOP" differs same
py "$tmp/mut-guard.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/ranged.model" >/dev/null 2>"$tmp/g.err"
_pm "$tmp/mut-guard.py"
_o=$ok
check "mutation: a guard that never fires (no warning at an unseen N) leaves the stderr empty, the real one warns -> RED" 0 "$(grep -c EXTRAPOLATION "$tmp/g.err")"
_pa guard "0	60	40	65.0|1	30	10	42.5|max	65.0	p90	65.0	budget	110	err_p90	5.0|" "$(py "$tmp/mut-guard.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/ranged.model" 2>&1 | tr "\n" "|")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: guard-never-fires"
# ---- p315: the fitted weight SUMS, the makespan floor + queue term, the fit date (cards ci-model-fitted-range-gate, ci-shard-count-queue-and-makespan-floor, ci-model-refit-window-and-variance) ----
# hand plan: shard 0 predicts 65.0 s (sum 60), shard 1 predicts 42.5 s (sum 30). Slack is 25%: a fitted-sum of 60..60 accepts 45..75, so shard 1 (30) is outside.
sed 's/^# m$/# m\n# fitted-sum: 60..60/' "$tmp/hand.model" > "$tmp/sum.model"
sumw() { py "${1:-$sm}" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "${2:-$tmp/sum.model}" ${3:-} 2>"$tmp/s.err" >"$tmp/s.out"; echo $?; }
check "sum guard: a shard whose weight sum (30) is outside the fitted sums 60..60 (+-25%) prints one SUM RANGE warning naming 1 of 2 shards, and still predicts (exit 0)" "0 1 1" "$(sumw) $(grep -c '^WARNING shard-model: SUM RANGE: 1 of 2 shards carry a weight sum outside 45..75 s' "$tmp/s.err") $(grep -c '^max' "$tmp/s.out")"
check "sum guard: --strict refuses (exit 2) and prints no prediction" "2 0" "$(sumw "$sm" "$tmp/sum.model" --strict) $(wc -l < "$tmp/s.out" | tr -d ' ')"
sed 's/^# fitted-sum: 60..60$/# fitted-sum: 30..60/' "$tmp/sum.model" > "$tmp/sumin.model"
check "sum guard: sums 30 and 60 inside the fitted 30..60 give no warning, even with --strict (exit 0)" "0 0" "$(sumw "$sm" "$tmp/sumin.model" --strict) $(grep -c WARNING "$tmp/s.err")"
check "sum guard: a model without a fitted-sum line is not sum-guarded (exit 0, no warning)" "0 0" "$(sumw "$sm" "$tmp/hand.model" --strict) $(grep -c WARNING "$tmp/s.err")"
check "sum guard: it is independent of N (this model has no fitted-shards line: only the sum range speaks)" 0 "$(sumw "$sm" "$tmp/sum.model" >/dev/null; grep -c EXTRAPOLATION "$tmp/s.err")"
bash "$here/scripts/evidence-record.sh" --shard-plan 16 2>/dev/null | py "$sm" predict - 2>"$tmp/s.err" >/dev/null
check "sum guard on the REAL model: the 16-shard plan (sums up to 362 s against a fit on 76..232) warns SUM RANGE" 1 "$(grep -c '^WARNING shard-model: SUM RANGE' "$tmp/s.err")"
check "sum guard on the REAL model: the 32-shard plan does not warn SUM RANGE" 0 "$(py "$sm" predict "$tmp/real.plan" 2>&1 >/dev/null | grep -c 'SUM RANGE')"
check "committed model: carries a fitted-sum range and a fit date" "1 1" "$(grep -c '^# fitted-sum: [0-9]*\.\.[0-9]*$' "$here/benchmarks/shard-model.tsv") $(grep -c '^# fitted: [0-9]\{4\}-[0-9][0-9]-[0-9][0-9]$' "$here/benchmarks/shard-model.tsv")"
py "$sm" fit "$tmp/runs" --write "$tmp/model8.tsv" >/dev/null 2>&1
check "fit --write: records the sums it saw as an integer range and today's UTC date as comment lines" "1 $(date -u +%Y-%m-%d)" "$(grep -c '^# fitted-sum: [0-9]*\.\.[0-9]*$' "$tmp/model8.tsv") $(sed -n 's/^# fitted: //p' "$tmp/model8.tsv")"
check "fit --write: the key set is unchanged by the new comment lines" "a b c err_p90 err_max n budget" "$(grep -v '^#' "$tmp/model8.tsv" | cut -f1 | tr '\n' ' ' | sed 's/ $//')"

# makespan floor + queue: the run line = floor / queue / phase / slots
runline() { py "${1:-$sm}" predict "${3:-$tmp/hand.plan}" --run --weights "$tmp/hand.weights" --model "$tmp/hand.model" ${2:-} 2>&1 | grep '^run'; }
check "floor: two shards (65.0, 42.5) on 2 slots: work/slots 53.8 < the longest shard 65.0, so the floor is the longest shard (one shard dominates), no queue" "run	floor	65.0	queue	0.0	phase	65.0	slots	2" "$(runline)"
check "floor: on 1 granted slot the floor is the total work 107.5 (> the longest 65.0), shard 1 waits 65.0 behind shard 0" "run	floor	107.5	queue	65.0	phase	107.5	slots	1" "$(runline "$sm" '--slots 1')"
printf '0\tx/big.sh\n1\tx/mid.sh\n2\tx/t1.sh\n3\tx/t2.sh\n4\tx/t3.sh\n' > "$tmp/five.plan"
# per shard: big {40} 0.25*40+0.5*40+30 = 60; mid {20} 45; t1..t3 {10} 37.5 each. FIFO on 2 slots: big@0 -> 60, mid@0 -> 45, t1@45 -> 82.5, t2@60 -> 97.5, t3@82.5 -> 120
check "queue: five shards (60, 45, 37.5 x3) FIFO on 2 slots: the last starts after 82.5 s in the queue, the phase ends at 120.0, above the floor 108.8 (work 217.5 / 2)" "run	floor	108.8	queue	82.5	phase	120.0	slots	2" "$(runline "$sm" '--slots 2' "$tmp/five.plan")"
printf '# m\na\t0.01\nb\t0.01\nc\t5\nerr_p90\t5\nerr_max\t9\nn\t10\nbudget\t110\n' > "$tmp/pool.model"
printf '0\tx/big.sh\n0\tx/mid.sh\n' | py "$sm" predict - --weights "$tmp/hand.weights" --model "$tmp/pool.model" 2>&1 | head -n 1 > "$tmp/pool.out"
check "pool floor: the model alone says 0.01*60 + 0.01*40 + 5 = 6.0 s for a shard of sum 60; 60 s of suites in a pool of 4 cannot take less than 60/4 + 5 = 20.0 s" "0	60	40	20.0" "$(cat "$tmp/pool.out")"

# fit date: a reweigh after the fit warns (the day, from --reweigh-date or git log of the weights file)
sed 's/^# m$/# m\n# fitted: 2026-12-01/' "$tmp/hand.model" > "$tmp/dated.model"
stalew() { py "$sm" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/dated.model" --reweigh-date "$1" ${2:-} 2>"$tmp/d.err" >"$tmp/d.out"; echo $?; }
check "stale: a reweigh on 2026-12-02 of a fit dated 2026-12-01 prints one STALE FIT warning naming both days, and still predicts (exit 0)" "0 1 1" "$(stalew 2026-12-02) $(grep -c '^WARN shard-model: STALE FIT: the model was fitted on 2026-12-01 but selftest-weights.tsv was reweighed on 2026-12-02' "$tmp/d.err") $(grep -c '^max' "$tmp/d.out")"
check "stale: a reweigh on the day of the fit (or before it) is not stale" "0 0" "$(stalew 2026-12-01) $(grep -c STALE "$tmp/d.err")"
check "stale: a model without a fit date is never stale" "0" "$(py "$sm" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/hand.model" --reweigh-date 2030-01-01 2>&1 >/dev/null | grep -c STALE)"
G="$tmp/gitw"; mkdir -p "$G"; cp "$tmp/hand.weights" "$G/w.tsv"
git -C "$G" init -q . && git -C "$G" add w.tsv && GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_COMMITTER_DATE="2026-12-10T12:00:00Z" git -C "$G" commit -q -m w
py "$sm" predict "$tmp/hand.plan" --weights "$G/w.tsv" --model "$tmp/dated.model" 2>&1 >/dev/null | grep STALE | sed 's/.*reweighed on \([0-9-]*\);.*/\1/' > "$tmp/g.day"
check "stale: with no --reweigh-date the day comes from the weights file's newest commit (git log, UTC): 2026-12-10" "2026-12-10" "$(cat "$tmp/g.day")"

# ---- mutations, one per feature: each must turn its case RED ----
sed 's/^    if "sum_min" not in model or not sums:$/    if True:/' "$sm" > "$tmp/mut-sum.py"
cmp -s "$sm" "$tmp/mut-sum.py" && check "mutation: sum guard sed is a NOOP" differs same
_pm "$tmp/mut-sum.py"
_o=$ok
check "mutation: a sum guard that never fires leaves 0 SUM RANGE warnings where the real one prints 1 -> RED" 0 "$(py "$tmp/mut-sum.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/sum.model" 2>&1 >/dev/null | grep -c 'SUM RANGE')"
_pa sumguard "0	60	40	65.0|1	30	10	42.5|max	65.0	p90	65.0	budget	110	err_p90	5.0|" "$(py "$tmp/mut-sum.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/sum.model" 2>&1 | tr "\n" "|")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: sum-guard-never-fires"
sed 's/^    floor = max(sum(preds) \/ granted, max(preds))$/    floor = 0.0/' "$sm" > "$tmp/mut-floor.py"
cmp -s "$sm" "$tmp/mut-floor.py" && check "mutation: floor sed is a NOOP" differs same
_pm "$tmp/mut-floor.py"
_o=$ok
check "mutation: a run floor of 0 (no work/slots, no longest shard) changes the run line -> RED" "differs" "$([ "$(runline "$tmp/mut-floor.py")" != "$(runline)" ] && echo differs || echo same)"
_pa floor "run	floor	0.0	queue	0.0	phase	65.0	slots	2" "$(runline "$tmp/mut-floor.py")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: run-floor-zero"
sed 's/^        queue = max(queue, t)$/        pass/' "$sm" > "$tmp/mut-queue.py"
cmp -s "$sm" "$tmp/mut-queue.py" && check "mutation: queue sed is a NOOP" differs same
_pm "$tmp/mut-queue.py"
_o=$ok
check "mutation: a model with no queue term reports 0.0 where the real one says 65.0 on one slot -> RED" "differs" "$([ "$(runline "$tmp/mut-queue.py" '--slots 1')" != "$(runline "$sm" '--slots 1')" ] && echo differs || echo same)"
_pa queue "run	floor	107.5	queue	0.0	phase	107.5	slots	1" "$(runline "$tmp/mut-queue.py" "--slots 1")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: no-queue-term"
sed 's/^    return sum(ws) \/ POOL + model\["c"\]$/    return 0.0/' "$sm" > "$tmp/mut-pool.py"
cmp -s "$sm" "$tmp/mut-pool.py" && check "mutation: pool-floor sed is a NOOP" differs same
printf '0\tx/big.sh\n0\tx/mid.sh\n' | py "$tmp/mut-pool.py" predict - --weights "$tmp/hand.weights" --model "$tmp/pool.model" 2>&1 | head -n 1 > "$tmp/pool.mut"
_pm "$tmp/mut-pool.py"
_o=$ok
check "mutation: a pool floor of 0 leaves the model's 6.0 s where the real floor says 20.0 s -> RED" "0	60	40	6.0" "$(cat "$tmp/pool.mut")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: pool-floor-zero"
sed 's/^    if "fitted" not in model or not reweighed or reweighed <= model\["fitted"\]:$/    if True:/' "$sm" > "$tmp/mut-stale.py"
cmp -s "$sm" "$tmp/mut-stale.py" && check "mutation: stale sed is a NOOP" differs same
_pm "$tmp/mut-stale.py"
_o=$ok
check "mutation: a stale check that never fires prints 0 STALE FIT lines for a reweigh the day after the fit (the real one prints 1) -> RED" 0 "$(py "$tmp/mut-stale.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/dated.model" --reweigh-date 2026-12-02 2>&1 >/dev/null | grep -c STALE)"
_pa stale "0	60	40	65.0|1	30	10	42.5|max	65.0	p90	65.0	budget	110	err_p90	5.0|" "$(py "$tmp/mut-stale.py" predict "$tmp/hand.plan" --weights "$tmp/hand.weights" --model "$tmp/dated.model" --reweigh-date 2026-12-02 2>&1 | tr "\n" "|")"
[ "$ok" -gt "$_o" ] && echo "MUTATION-RED: stale-never-fires"
echo "shard-model-selftest: $ok ok, $bad failed"
[ "$bad" -eq 0 ]
