#!/usr/bin/env bash
# eval-cost-selftest.sh -- proves benchmarks/eval/estimate_cost.py (per-family cost estimate + prereg checker) and the cost-unknown rule of
# ext-ab.sh (lib/spent.py: a cell with a missing/None cost counts as its per-cell cap, never 0). Hermetic: synthetic rows, a stubbed run.sh, no model.
# Mutations (copies of the subject): MUT:flat-mean (the p90 estimate computed from the mean) must make the under-estimate case pass -> the case goes RED;
# MUT:none-is-zero (a None cost counted as 0) must break the cap case and let ext-ab start a cell past the cap.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; hand-computed numbers on a synthetic fixture (see the comments at the fixture)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E="$here/../../benchmarks/eval"
_td="${TMPDIR:-/tmp}"; tmp="$(mktemp -d "${_td%/}/eval-cost-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { failed=$((failed + 1)); echo "FAIL $1: $(printf '%s' "${2:-}" | tail -n 3 | cut -c1-200)"; }
want() { # <label> <want rc> <got rc> <out> <substring>
  if [[ "$3" == "$2" && "$4" == *"$5"* ]]; then pass "$1"; else fail "$1 (rc $3, want $2; want '$5')" "$4"; fi
}
# FIXTURE (hand-computed, margin 1.0, 2 arms, n 1): prod-new:scaffold history 0.1..0.9 plus one None (= cap 1.0): mean 0.55, p90 (nearest rank, 9th of 10) 0.9;
# prod-spec:other history 0.1 x4: mean 0.1, p90 0.1. Prereg: scaffold tasks a b (4 cells), other task c (2 cells).
#   mean-based = 4 x 0.55 + 2 x 0.1 = 2.4 | p90-based = 4 x 0.9 + 2 x 0.1 = 3.8 | margin 1.5 -> 3.6 / 5.7
python3 -I -B - "$tmp" <<'PY'
import json, sys
d = sys.argv[1]
rows = []
for i, c in enumerate([0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, None]):
    rows.append({"task": "a" if i % 2 else "b", "skill": "prod-new", "kind": "scaffold", "arm": "skill", "rep": 1, "cost_usd": c})
for i in range(4):
    rows.append({"task": "c", "skill": "prod-spec", "kind": "plan-x", "arm": "skill", "rep": 1, "cost_usd": 0.1})
open(d + "/hist.jsonl", "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
G = "graders:\n  corpus/x/grade.sh: " + "0" * 64 + "\n"
def prereg(name, tasks, extra=""):
    open(d + "/" + name, "w").write("version: 1\ndate: 2026-12-17\nhypothesis: \"h\"\ncontrast: arm\narms: [skill, bare]\nhost: claude\ntasks:\n"
        + "".join("  - %s\n" % t for t in tasks) + "n: 1\nscore: behaviour\ndecision_rule: ci-above-zero\n" + extra + G)
T = ["prod-new/a", "prod-new/b", "prod-spec/c"]
prereg("ok.yaml", T, "cost_estimate_usd: 3.8\n")
prereg("flat.yaml", T, "cost_estimate_usd: 3.0\n")
prereg("flatreason.yaml", T, "cost_estimate_usd: 3.0\ncost_reason: \"n=1 pilot, the owner accepts the risk\"\n")
prereg("nocost.yaml", T)
prereg("nohist.yaml", T + ["prod-new/zz"], "cost_estimate_usd: 99\n")
# the 12-16 flat figure: 0.18 per cell x 6 cells
prereg("old.yaml", T, "cost_estimate_usd: 1.08\n")
PY
est() { python3 -I -B "${EST:-$E/estimate_cost.py}" "$@" 2>&1; }
H="$tmp/hist.jsonl"
out="$(est estimate "$tmp/ok.yaml" "$H" --margin 1.0 --cap 1.0)"; rc=$?
want "estimate reproduces the hand-computed totals (mean 2.40, p90 3.80)" 0 "$rc" "$out" "mean-based USD 2.40  p90-based USD 3.80"
[[ "$out" == *"prod-new:scaffold"*"cost-unknown 1"*"mean 0.5500 p90 0.9000"* ]] && pass "per-family line: scaffold mean 0.55, p90 0.90, one cost-unknown counted at the cap" || fail "family line" "$out"
out="$(est estimate "$tmp/ok.yaml" "$H" --margin 1.5 --cap 1.0)"; rc=$?
want "margin 1.5 scales both (3.60 / 5.70)" 0 "$rc" "$out" "mean-based USD 3.60  p90-based USD 5.70"
out="$(est estimate "$tmp/ok.yaml" "$H" --margin 1.0 --cap 1.0 --arms 4)"; want "--arms 4 doubles the cells (4.80 / 7.60)" 0 "$?" "$out" "mean-based USD 4.80  p90-based USD 7.60"
out="$(est estimate "$tmp/nohist.yaml" "$H" --margin 1.0)"; rc=$?
want "a task with no history is REFUSED (exit 2)" 2 "$rc" "$out" "no history for task(s): prod-new/zz"
out="$(est estimate "$tmp/nohist.yaml" "$H" --margin 1.0 --cap 1.0 --partial)"; rc=$?
want "--partial flags it and leaves it out of the totals" 0 "$rc" "$out" "FLAG -- no history for prod-new/zz"
out="$(est check "$tmp/ok.yaml" "$H" --margin 1.0 --cap 1.0)"; want "check: stated 3.80 >= p90 3.80 -> ok" 0 "$?" "$out" "estimate_cost: ok"
out="$(est check "$tmp/flat.yaml" "$H" --margin 1.0 --cap 1.0)"; rc=$?
want "check: stated 3.00 (above the mean 2.40, below the p90 3.80), no reason -> UNDER-ESTIMATE" 1 "$rc" "$out" "UNDER-ESTIMATE"
out="$(est check "$tmp/old.yaml" "$H" --margin 1.0 --cap 1.0)"; want "check: the flat per-cell figure is flagged" 1 "$?" "$out" "UNDER-ESTIMATE"
out="$(est check "$tmp/flatreason.yaml" "$H" --margin 1.0 --cap 1.0)"; want "check: an under-estimate carrying a cost_reason passes, and says so" 0 "$?" "$out" "with a stated reason"
out="$(est check "$tmp/nocost.yaml" "$H" --margin 1.0 --cap 1.0)"; want "check: no cost_estimate_usd -> REFUSED" 2 "$?" "$out" "states no cost_estimate_usd"
out="$(est check "$tmp/nohist.yaml" "$H" --margin 1.0 --cap 1.0)"; want "check: a task without history -> REFUSED" 2 "$?" "$out" "no history"
out="$(est check "$tmp/nocost.yaml" "$H" --margin 1.0 --cap 1.0 --stated 3.9)"; want "check: --stated overrides (an already published prereg)" 0 "$?" "$out" "estimate_cost: ok"
# MUT:flat-mean -- the p90 estimate taken from the mean: the under-estimate is no longer flagged (the case above would go RED)
mkdir -p "$tmp/m1"; cp -R "$E/lib" "$tmp/m1/lib"; sed 's/est_p90": cells \* p90(cs) \* margin/est_p90": cells * mean * margin/' "$E/estimate_cost.py" >"$tmp/m1/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m1/estimate_cost.py" && fail "MUT:flat-mean did not apply" ""
out="$(EST="$tmp/m1/estimate_cost.py" est check "$tmp/flat.yaml" "$H" --margin 1.0 --cap 1.0)"; rc=$?
[[ $rc -eq 0 ]] && pass "MUT:flat-mean lets the stated 3.00 through (rc 0), so the 'UNDER-ESTIMATE' case above is RED on it" || fail "MUT:flat-mean still flagged" "$out"
# lib/spent.py: a None / missing / non-numeric cost counts as the task's cap
cat >"$tmp/s.jsonl" <<'J'
{"task": "t1", "arm": "skill", "rep": 1, "cost_usd": 0.25}
{"task": "t1", "arm": "bare", "rep": 1, "cost_usd": null, "timed_out": true, "exit": 124}
{"task": "t2", "arm": "bare", "rep": 1}
{"task": "t3", "arm": "bare", "rep": 1, "cost_usd": "n/a"}
J
sp() { python3 -I -B "${SP:-$E/lib/spent.py}" "$tmp/s.jsonl" t1=2.0 t2=1.5; }
out="$(sp 2>"$tmp/err")"
[[ "$out" == "5.7500" ]] && pass "spent: 0.25 + t1 None at its cap 2.0 + t2 missing at 1.5 + unknown task t3 at the largest cap 2.0 = 5.75" || fail "spent total" "$out"
[[ "$(grep -c 'cost-unknown' "$tmp/err")" == 3 && "$(grep -c 'cost-unknown t1 bare rep 1 counted at its cap USD 2.0000' "$tmp/err")" == 1 ]] && pass "spent: each unknown cell is logged as cost-unknown" || fail "cost-unknown log" "$(cat "$tmp/err")"
# MUT:none-is-zero
mkdir -p "$tmp/m2"; sed 's/                t += cap/                t += 0/' "$E/lib/spent.py" >"$tmp/m2/spent.py"
cmp -s "$E/lib/spent.py" "$tmp/m2/spent.py" && fail "MUT:none-is-zero did not apply" ""
out="$(SP="$tmp/m2/spent.py" sp 2>/dev/null)"; [[ "$out" == "0.2500" ]] && pass "MUT:none-is-zero gives 0.25, so the 'counts as its cap' case above is RED on it" || fail "MUT:none-is-zero" "$out"
# ext-ab.sh end to end on a stub run.sh: the cap check sees the None cell at its cap and STOPs
mkx() { local X="$tmp/$1/benchmarks/eval"; mkdir -p "$X/lib"; cp "$E"/lib/*.py "$X/lib/"; cp "$E/lib/jget.py" "$E/lib/prereg.py" "$X/lib/"; cp "$E/ext-ab.sh" "$X/"
  [[ -n "${2:-}" ]] && cp "$2" "$X/lib/spent.py"
  printf '#!/usr/bin/env bash\necho "STUBRAN $*" >&2\nexit 0\n' >"$X/run.sh"; printf '#!/usr/bin/env bash\necho ok\n' >"$X/lib/authcheck.sh"
  mkdir -p "$X/corpus"; mkdir -p "$tmp/thr/prod-spec/t1"; echo '{"max_budget_usd": 2.0}' >"$tmp/thr/prod-spec/t1/task.json"; echo "$X"; }
printf '{"task": "t1", "arm": "skill", "rep": 1, "cost_usd": null, "timed_out": true, "exit": 124}\n' >"$tmp/ext.jsonl"
X="$(mkx e1)"; out="$(cd "$X" && env EVAL_LIVE=1 bash "$X/ext-ab.sh" "$tmp/ext.jsonl" 3.5 1 -- "$tmp/thr/prod-spec/t1" 2>&1)"; rc=$?
[[ $rc -eq 0 && "$out" == *"STOP -- spent USD 2.0000 + this cell's cap USD 2.0"* && "$out" != *STUBRAN* && "$out" == *cost-unknown* ]] && pass "ext-ab.sh: a None-cost cell counts as its cap (spent 2.0 + 2.0 > 3.5 -> STOP, no cell started, cost-unknown logged)" || fail "ext-ab None cell" "$out"
X="$(mkx e2 "$tmp/m2/spent.py")"; out="$(cd "$X" && env EVAL_LIVE=1 bash "$X/ext-ab.sh" "$tmp/ext.jsonl" 3.5 1 -- "$tmp/thr/prod-spec/t1" 2>&1)"
[[ "$out" == *STUBRAN* ]] && pass "MUT:none-is-zero in ext-ab.sh starts a cell past the cap (the case above is RED on it)" || fail "mutant did not start a cell" "$out"
# --- run gate (estimate_cost.py gate): the p90 estimate must fit the run's cap; an uncomputable estimate is refused ---
gate() { est gate "$tmp/ok.yaml" "$H" --margin 1.0 --cap 1.0 "$@"; }
out="$(gate --run-cap 3.8)"; want "gate: p90 estimate 3.80 <= run cap 3.80 -> ok" 0 "$?" "$out" "gate ok"
out="$(gate --run-cap 3.0)"; want "gate: p90 estimate 3.80 > run cap 3.00 -> REFUSED" 2 "$?" "$out" "exceeds the run cap"
out="$(gate)"; want "gate: no --run-cap -> REFUSED" 2 "$?" "$out" "finite --run-cap"
out="$(gate --run-cap nan)"; want "gate: a NaN run cap -> REFUSED" 2 "$?" "$out" "finite --run-cap"
out="$(est gate "$tmp/nohist.yaml" "$H" --margin 1.0 --run-cap 999)"; want "gate: a task without history (estimate uncomputable) -> REFUSED even under a huge cap" 2 "$?" "$out" "no history"
out="$(est gate "$tmp/ok.yaml" "$tmp/absent.jsonl" --margin 1.0 --run-cap 999)"; want "gate: no history file -> REFUSED" 2 "$?" "$out" "REFUSED"
: >"$tmp/empty.jsonl"; out="$(est gate "$tmp/ok.yaml" "$tmp/empty.jsonl" --margin 1.0 --run-cap 999)"; want "gate: an empty history -> REFUSED" 2 "$?" "$out" "no history"
# MUT:no-cap-compare -- the comparison removed: the over-cap run passes
mkdir -p "$tmp/m3"; cp -R "$E/lib" "$tmp/m3/lib"; sed 's/if prior + e\["est_p90"\] > rc_ + 1e-9:/if False:/' "$E/estimate_cost.py" >"$tmp/m3/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m3/estimate_cost.py" && fail "MUT:no-cap-compare did not apply" ""
out="$(EST="$tmp/m3/estimate_cost.py" gate --run-cap 3.0)"; rc=$?
[[ $rc -eq 0 ]] && pass "MUT:no-cap-compare lets the over-cap run through (rc 0), so the 'estimate > run cap -> REFUSED' case above is RED on it" || fail "MUT:no-cap-compare still refused" "$out"
# ext-ab.sh must call the gate on a real-corpus run (wiring)
grep -q 'estimate_cost.py" gate "\$EVAL_PREREG" "\$EVAL_COST_HISTORY" --run-cap "\$cap"' "$E/ext-ab.sh" && pass "ext-ab.sh calls estimate_cost.py gate with the run cap" || fail "ext-ab.sh does not call the gate" ""
grep -q 'REFUSING -- set EVAL_COST_HISTORY' "$E/ext-ab.sh" && pass "ext-ab.sh refuses a real-corpus run without a cost history" || fail "ext-ab.sh history refusal missing" ""
# --- invalid costs (negative / NaN / Infinity) count at the cap, in spent and in the history ---
cat >"$tmp/bad.jsonl" <<'J'
{"task": "t1", "arm": "skill", "rep": 1, "cost_usd": -5}
{"task": "t1", "arm": "bare", "rep": 1, "cost_usd": 1}
J
out="$(python3 -I -B "$E/lib/spent.py" "$tmp/bad.jsonl" t1=2.0 2>"$tmp/err2")"
[[ "$out" == "3.0000" && "$(grep -c 'cost-invalid t1 skill rep 1 counted at its cap USD 2.0000' "$tmp/err2")" == 1 ]] && pass "spent: -5 and 1 is 3.00 (the negative at its cap 2.0), not -4; logged cost-invalid" || fail "spent negative" "$out $(cat "$tmp/err2")"
printf '{"task": "t1", "arm": "a", "rep": 1, "cost_usd": NaN}\n{"task": "t1", "arm": "b", "rep": 1, "cost_usd": Infinity}\n{"task": "t1", "arm": "c", "rep": 1, "cost_usd": -Infinity}\n' >"$tmp/nan.jsonl"
out="$(python3 -I -B "$E/lib/spent.py" "$tmp/nan.jsonl" t1=2.0 2>"$tmp/err3")"
[[ "$out" == "6.0000" && "$(grep -c 'cost-invalid' "$tmp/err3")" == 3 ]] && pass "spent: NaN, Infinity and -Infinity each count at the cap (6.00), logged cost-invalid" || fail "spent nan/inf" "$out $(cat "$tmp/err3")"
printf '{"task": "t1", "arm": "skill", "rep": 1, "cost_usd": 0.5}\n{"task": "t1", "arm": "skill", "rep": 1, "cost_usd": 0.5}\n' >"$tmp/retry.jsonl"
out="$(python3 -I -B "$E/lib/spent.py" "$tmp/retry.jsonl" t1=2.0 2>/dev/null)"; [[ "$out" == "1.0000" ]] && pass "spent: two rows for one cell (a retry) both count (safe direction)" || fail "spent retry" "$out"
# MUT:negative-is-credit -- the old rule (any number counts as itself)
mkdir -p "$tmp/m4"; sed 's/ and math.isfinite(c) and c >= 0:/:/' "$E/lib/spent.py" >"$tmp/m4/spent.py"
cmp -s "$E/lib/spent.py" "$tmp/m4/spent.py" && fail "MUT:negative-is-credit did not apply" ""
out="$(python3 -I -B "$tmp/m4/spent.py" "$tmp/bad.jsonl" t1=2.0 2>/dev/null)"; [[ "$out" == "-4.0000" ]] && pass "MUT:negative-is-credit gives -4.00, so the 'negative counts at its cap' case above is RED on it" || fail "MUT:negative-is-credit" "$out"
python3 -I -B - "$tmp" <<'PYEND'
import json, sys
d = sys.argv[1]
rows = [{"task": "c", "skill": "prod-spec", "kind": "plan-x", "arm": "skill", "rep": 1, "cost_usd": 0.1} for _ in range(4)]
rows += [{"task": "c", "skill": "prod-spec", "kind": "plan-x", "arm": "skill", "rep": 1, "cost_usd": v} for v in (-5, float("nan"), float("inf"))]
open(d + "/hist-bad.jsonl", "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
open(d + "/c.yaml", "w").write("version: 1\ndate: 2026-12-17\nhypothesis: \"h\"\ncontrast: arm\narms: [skill, bare]\nhost: claude\ntasks:\n  - prod-spec/c\nn: 1\nscore: behaviour\ndecision_rule: ci-above-zero\ncost_estimate_usd: 9\ngraders:\n  corpus/x/grade.sh: " + "0" * 64 + "\n")
PYEND
out="$(est estimate "$tmp/c.yaml" "$tmp/hist-bad.jsonl" --margin 1.0 --cap 1.0)"
[[ "$out" == *"cost-unknown 3"*"mean 0.4857 p90 1.0000"*"p90-based USD 2.00"* ]] && pass "history: -5, NaN, Infinity count at the cap 1.0 (mean 0.4857, p90 1.00), not lowering the estimate" || fail "history invalid" "$out"
out="$(est gate "$tmp/c.yaml" "$tmp/hist-bad.jsonl" --margin 1.0 --cap 1.0 --run-cap 1.9)"; want "gate: invalid history costs raise the p90 to the cap, so 2.00 > run cap 1.90 -> REFUSED" 2 "$?" "$out" "exceeds the run cap"
# --- ext-ab.sh end to end on a REAL-corpus (generated, scratch) task: the cost gate refuses BEFORE run.sh, by behaviour ---
mkg() { # <name> [ext-ab.sh to use]: a scratch eval tree with one corpus task, its controls, a prereg whose grader digests are generated, a stub run.sh
  local X="$tmp/$1/benchmarks/eval"; mkdir -p "$X/lib" "$X/corpus/prod-spec/t1/controls"; cp "$E"/lib/*.py "$X/lib/"; cp "$E/estimate_cost.py" "$X/"; cp "${2:-$E/ext-ab.sh}" "$X/ext-ab.sh"
  printf '#!/usr/bin/env bash\necho "STUBRAN $*" >&2\nexit 0\n' >"$X/run.sh"; printf '#!/usr/bin/env bash\necho ok\n' >"$X/lib/authcheck.sh"
  echo '{"max_budget_usd": 2.0}' >"$X/corpus/prod-spec/t1/task.json"; echo '#!/bin/sh' >"$X/corpus/prod-spec/t1/grade.sh"
  echo p >"$X/corpus/prod-spec/t1/controls/positive.md"; echo n >"$X/corpus/prod-spec/t1/controls/negative.md"
  python3 -I -B "$X/lib/prereg.py" template "$X/corpus" "h" arm 1 claude 2026-12-17 prod-spec/t1 >"$X/prereg.yaml"; echo "$X"; }
for _i in 1 2 3; do printf '{"task": "t1", "skill": "prod-spec", "kind": "plan-x", "arm": "skill", "rep": 1, "cost_usd": 1.0}\n'; done >"$tmp/gh.jsonl"   # 3 rows: the least MIN_HISTORY accepts
# 1 task x 2 arms x n 1 = 2 cells, history 1.0 per cell, margin 1.2 -> p90 estimate USD 2.40
ea() { # <X> <cap> [env...]: run ext-ab.sh with the prereg and the history
  local X="$1" c="$2"; shift 2; (cd "$X" && env EVAL_LIVE=1 EVAL_PREREG="$X/prereg.yaml" "$@" bash "$X/ext-ab.sh" "$tmp/gout.jsonl" "$c" 1 -- "$X/corpus/prod-spec/t1" 2>&1); }
X="$(mkg g1)"; out="$(ea "$X" 3.5 EVAL_COST_HISTORY="$tmp/gh.jsonl")"
[[ "$out" == *"gate ok"* && "$out" == *STUBRAN* ]] && pass "ext-ab.sh e2e: p90 estimate 2.40 <= cap 3.50 proceeds to run.sh (control)" || fail "ext-ab e2e below-cap control" "$out"
out="$(ea "$X" 2.0 EVAL_COST_HISTORY="$tmp/gh.jsonl")"
[[ "$out" == *"exceeds the run cap USD 2.00"* && "$out" == *"REFUSING"* && "$out" != *STUBRAN* ]] && pass "ext-ab.sh e2e: p90 estimate 2.40 > cap 2.00 is REFUSED and run.sh was never called" || fail "ext-ab e2e over-cap" "$out"
out="$(ea "$X" 3.5)"; [[ "$out" == *"REFUSING -- set EVAL_COST_HISTORY"* && "$out" != *STUBRAN* ]] && pass "ext-ab.sh e2e: no EVAL_COST_HISTORY is REFUSED before run.sh" || fail "ext-ab e2e no history" "$out"
: >"$tmp/gempty.jsonl"; out="$(ea "$X" 3.5 EVAL_COST_HISTORY="$tmp/gempty.jsonl")"; [[ "$out" == *"REFUSING"* && "$out" != *STUBRAN* ]] && pass "ext-ab.sh e2e: an uncomputable estimate (empty history) is REFUSED before run.sh" || fail "ext-ab e2e empty history" "$out"
# MUT:no-gate-call -- the gate call in ext-ab.sh replaced by `true`: the over-cap run starts
sed 's|python3 -I -B "\$here/estimate_cost.py" gate|echo 0 >"$estf"; true|' "$E/ext-ab.sh" >"$tmp/ext-ab.m5.sh"
cmp -s "$E/ext-ab.sh" "$tmp/ext-ab.m5.sh" && fail "MUT:no-gate-call did not apply" ""
X="$(mkg g2 "$tmp/ext-ab.m5.sh")"; out="$(ea "$X" 2.0 EVAL_COST_HISTORY="$tmp/gh.jsonl")"
[[ "$out" == *STUBRAN* ]] && pass "MUT:no-gate-call in ext-ab.sh starts the over-cap run (the e2e REFUSED case above is RED on it)" || fail "MUT:no-gate-call still refused" "$out"
# ===== p385 validator fixes =====
# --- 1. --cap / --margin: refuse non-finite, <= 0 cap, margin < 1.0 (the documented minimum: a margin only inflates) ---
for bad in "--cap 0" "--cap -1" "--cap nan" "--cap inf" "--margin 0" "--margin 0.5" "--margin nan" "--margin -1"; do
  out="$(est estimate "$tmp/ok.yaml" "$H" --margin 1.0 --cap 1.0 $bad)"; want "refused: $bad" 2 "$?" "$out" "REFUSED -- --"
done
out="$(est gate "$tmp/c.yaml" "$tmp/hist-bad.jsonl" --margin 1.0 --cap nan --run-cap 99)"; want "gate: --cap nan with a negative history cost no longer passes" 2 "$?" "$out" "--cap must be a finite number > 0"
out="$(est gate "$tmp/c.yaml" "$tmp/hist-bad.jsonl" --margin 1.0 --cap 1.0 --run-cap 0)"; want "gate: --run-cap 0 -> REFUSED" 2 "$?" "$out" "finite --run-cap"
mkdir -p "$tmp/m6"; cp -R "$E/lib" "$tmp/m6/lib"; sed 's/if not (math.isfinite(opt\["--cap"\]) and opt\["--cap"\] > 0):/if False:/' "$E/estimate_cost.py" >"$tmp/m6/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m6/estimate_cost.py" && fail "MUT:no-cap-validation did not apply" ""
out="$(EST="$tmp/m6/estimate_cost.py" est gate "$tmp/c.yaml" "$tmp/hist-bad.jsonl" --margin 1.0 --cap 0 --run-cap 99)"; rc=$?
[[ $rc -eq 0 ]] && pass "MUT:no-cap-validation lets --cap 0 through the gate (rc 0), so the cap cases above are RED on it" || fail "MUT:no-cap-validation still refused" "$out"
mkdir -p "$tmp/m7"; cp -R "$E/lib" "$tmp/m7/lib"; sed 's/opt\["--margin"\] >= MIN_MARGIN/True/' "$E/estimate_cost.py" >"$tmp/m7/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m7/estimate_cost.py" && fail "MUT:no-margin-floor did not apply" ""
out="$(EST="$tmp/m7/estimate_cost.py" est estimate "$tmp/ok.yaml" "$H" --margin 0.5 --cap 1.0)"; rc=$?
[[ $rc -eq 0 ]] && pass "MUT:no-margin-floor accepts --margin 0.5 (rc 0), so the margin cases above are RED on it" || fail "MUT:no-margin-floor still refused" "$out"
# --- 3. history: >= 3 rows per family used; rows disagreeing on a (skill, task) family refused ---
python3 -I -B - "$tmp" <<'PYEND'
import json, sys
d = sys.argv[1]
row = lambda k, c: {"task": "c", "skill": "prod-spec", "kind": k, "arm": "skill", "rep": 1, "cost_usd": c}
w = lambda n, rs: open(d + "/" + n, "w").write("\n".join(json.dumps(r) for r in rs) + "\n")
w("hist-thin.jsonl", [row("plan-x", 0.1), row("plan-x", 0.1)])
w("hist-conflict.jsonl", [row("plan-x", 0.1)] * 3 + [row("scaffold", 0.1)] * 3)
w("hist-same-name.jsonl", [row("plan-x", 0.1)] * 3 + [{"task": "c", "skill": "prod-new", "kind": "scaffold", "arm": "skill", "rep": 1, "cost_usd": 0.1}] * 3)
PYEND
out="$(est estimate "$tmp/c.yaml" "$tmp/hist-thin.jsonl" --margin 1.0 --cap 1.0)"; want "history: 2 rows for a family -> REFUSED (minimum 3)" 2 "$?" "$out" "fewer than 3 history rows for prod-spec:other (2 rows)"
out="$(est gate "$tmp/c.yaml" "$tmp/hist-thin.jsonl" --margin 1.0 --cap 1.0 --run-cap 99)"; want "history: the gate refuses a thin history too" 2 "$?" "$out" "fewer than 3"
out="$(est estimate "$tmp/c.yaml" "$tmp/hist-conflict.jsonl" --margin 1.0 --cap 1.0)"; want "history: rows disagreeing on one task's family -> REFUSED" 2 "$?" "$out" "disagree on the family of prod-spec/c"
out="$(est estimate "$tmp/c.yaml" "$tmp/hist-same-name.jsonl" --margin 1.0 --cap 1.0)"; want "history: the same task name under two skills is keyed apart (3 rows each, ok)" 0 "$?" "$out" "prod-spec:other"
mkdir -p "$tmp/m8"; cp -R "$E/lib" "$tmp/m8/lib"; sed 's/^MIN_HISTORY = 3/MIN_HISTORY = 1/' "$E/estimate_cost.py" >"$tmp/m8/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m8/estimate_cost.py" && fail "MUT:no-min-history did not apply" ""
out="$(EST="$tmp/m8/estimate_cost.py" est estimate "$tmp/c.yaml" "$tmp/hist-thin.jsonl" --margin 1.0 --cap 1.0)"; [[ $? -eq 0 ]] && pass "MUT:no-min-history accepts a 2-row history, so the thin-history cases are RED on it" || fail "MUT:no-min-history still refused" "$out"
mkdir -p "$tmp/m9"; cp -R "$E/lib" "$tmp/m9/lib"; sed 's/tf.setdefault(k, f) != f/tf.__setitem__(k, f) or False/' "$E/estimate_cost.py" >"$tmp/m9/estimate_cost.py"
cmp -s "$E/estimate_cost.py" "$tmp/m9/estimate_cost.py" && fail "MUT:last-row-wins did not apply" ""
out="$(EST="$tmp/m9/estimate_cost.py" est estimate "$tmp/c.yaml" "$tmp/hist-conflict.jsonl" --margin 1.0 --cap 1.0)"; [[ $? -eq 0 ]] && pass "MUT:last-row-wins accepts the conflicting rows, so the conflict case is RED on it" || fail "MUT:last-row-wins still refused" "$out"
# --- 2. the cumulative per-prereg spend ledger, end to end through ext-ab.sh (a stub run.sh that SPENDS 1.0 per cell and verifies its token) ---
spendstub() { cat >"$1/run.sh" <<'STUB'
#!/usr/bin/env bash
o="" ; while [[ $# -gt 0 ]]; do [[ "$1" == --out ]] && o="$2"; shift; done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 -I -B "$here/lib/ledger.py" verify "$EVAL_SPEND_LEDGER" "$EVAL_EXTAB_TOKEN" && echo TOKENOK >&2
echo "STUBRAN" >&2
printf '{"task": "t1", "arm": "x", "rep": 1, "cost_usd": 1.0}\n' >>"$o"
STUB
}
eb() { # <X> <out-name> <cap> [env...]
  local X="$1" o="$2" c="$3"; shift 3; (cd "$X" && env EVAL_LIVE=1 EVAL_PREREG="$X/prereg.yaml" EVAL_COST_HISTORY="$tmp/gh.jsonl" "$@" bash "$X/ext-ab.sh" "$tmp/$o" "$c" 1 -- "$X/corpus/prod-spec/t1" 2>&1); }
X="$(mkg l1)"; spendstub "$X"
out="$(eb "$X" l1a.jsonl 4.0)"
[[ "$out" == *TOKENOK* && "$out" == *"spent=2.0000"* ]] && pass "ledger: run 1 (estimate 2.40 <= cap 4.00) runs; the stub run.sh sees a valid run token; spent 2.00" || fail "ledger run 1" "$out"
L="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$L")" == "2.0000" ]] && pass "ledger: the ledger sits in the central state dir and records 2.00 spent by run 1" || fail "ledger prior" "$(cat "$L" 2>&1)"
out="$(eb "$X" l1b.jsonl 4.0)"
[[ "$out" == *"prior spend USD 2.00 + p90 estimate USD 2.40 exceeds the run cap USD 4.00"* && "$out" != *STUBRAN* ]] && pass "ledger: run 2 with a NEW out file is REFUSED (2.00 + 2.40 > 4.00): a new out does not reset spent" || fail "ledger run 2 new out" "$out"
rm -f "$L"
out="$(eb "$X" l1c.jsonl 50)"
[[ "$out" == *"deleted ledger"* && "$out" != *STUBRAN* ]] && pass "ledger: a deleted ledger (run-start marker present) is REFUSED, even under a huge cap" || fail "ledger deleted" "$out"
# mutants: the gate call without --ledger (spend resets), and a ledger that ignores its marker
sed 's| --ledger "\$ledger" --est-file| --est-file|' "$E/ext-ab.sh" >"$tmp/ext-ab.m10.sh"; cmp -s "$E/ext-ab.sh" "$tmp/ext-ab.m10.sh" && fail "MUT:no-ledger-in-gate did not apply" ""
X="$(mkg l2 "$tmp/ext-ab.m10.sh")"; spendstub "$X"; eb "$X" l2a.jsonl 4.0 >/dev/null; out="$(eb "$X" l2b.jsonl 4.0)"
[[ "$out" == *STUBRAN* ]] && pass "MUT:no-ledger-in-gate lets run 2 (new out) spend again (the ledger case is RED on it)" || fail "MUT:no-ledger-in-gate still refused" "$out"
mkdir -p "$tmp/m11"; sed 's/        if os.path.exists(sent):/        if False:/' "$E/lib/ledger.py" >"$tmp/m11/ledger.py"; cmp -s "$E/lib/ledger.py" "$tmp/m11/ledger.py" && fail "MUT:marker-ignored did not apply" ""
X="$(mkg l3)"; spendstub "$X"; cp "$tmp/m11/ledger.py" "$X/lib/ledger.py"; eb "$X" l3a.jsonl 50 >/dev/null; rm -f "$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"; out="$(eb "$X" l3b.jsonl 50)"
[[ "$out" == *STUBRAN* ]] && pass "MUT:marker-ignored accepts a deleted ledger (the deleted-ledger case is RED on it)" || fail "MUT:marker-ignored still refused" "$out"
# an empty EVAL_COST_HISTORY is refused like an unset one, before run.sh
X="$(mkg g9)"; out="$(ea "$X" 3.5 EVAL_COST_HISTORY=)"; [[ "$out" == *"REFUSING -- set EVAL_COST_HISTORY"* && "$out" != *STUBRAN* ]] && pass "ext-ab.sh e2e: an EMPTY EVAL_COST_HISTORY is REFUSED before run.sh" || fail "ext-ab e2e empty-string history" "$out"
# --- 4. run.sh refuses a paid real-corpus cell outside ext-ab.sh (guard only: the copy is cut right after the guard, no host, no model) ---
mkr() { # <name> [run.sh source]: a scratch eval tree whose run.sh ends at the guard
  local X="$tmp/$1/benchmarks/eval"; mkdir -p "$X/lib" "$X/corpus/prod-spec/t1"; cp "$E"/lib/* "$X/lib/"; echo '{"max_budget_usd": 2.0}' >"$X/corpus/prod-spec/t1/task.json"
  awk '/^export EVAL_TASK_DIR/{print "echo GUARD-PASSED"; exit} {print}' "${2:-$E/run.sh}" >"$X/run.sh"; echo "$X"; }
rr() { local X="$1"; shift; (cd "$X" && env "$@" 2>&1); }
X="$(mkr r1)"; mkdir -p "$tmp/thr2/prod-spec/t9"; echo '{"max_budget_usd": 1.0}' >"$tmp/thr2/prod-spec/t9/task.json"
RT="$X/corpus/prod-spec/t1"; RA=(--arm skill --rep 1 --out "$tmp/r.jsonl")
out="$(rr "$X" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: a real-corpus cell run directly is REFUSED" 2 "$?" "$out" "REFUSING a paid cell of a real-corpus task outside ext-ab.sh"
out="$(rr "$X" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host stub)"; want "run.sh: the stub host (no spend) is exempt" 0 "$?" "$out" "GUARD-PASSED"
out="$(rr "$X" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude --preflight)"; want "run.sh: --preflight (runs nothing) is exempt" 0 "$?" "$out" "GUARD-PASSED"
out="$(rr "$X" bash "$X/run.sh" --task "$tmp/thr2/prod-spec/t9" "${RA[@]}" --host claude)"; want "run.sh: a throwaway task dir outside the corpus is exempt (the selftests' path)" 0 "$?" "$out" "GUARD-PASSED"
LG="$tmp/r-ledger.jsonl"
withlock() { local l="$1"; shift; ( exec 9>>"${l%.jsonl}.lock"; python3 -I -B "$E/lib/ledger.py" lock "$l" && "$@" ); }   # a live run: the lock is held for the command's life
tok="$(withlock "$LG" python3 -I -B "$E/lib/ledger.py" begin "$LG" o 0 1 5)"
out="$(withlock "$LG" rr "$X" EVAL_EXTAB_TOKEN="$tok" EVAL_SPEND_LEDGER="$LG" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: a begun ext-ab run token (lock held by the live run) passes" 0 "$?" "$out" "GUARD-PASSED"
out="$(withlock "$LG" rr "$X" EVAL_EXTAB_TOKEN="bogus" EVAL_SPEND_LEDGER="$LG" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: an unknown token is REFUSED" 2 "$?" "$out" "REFUSING a paid cell"
out="$(rr "$X" EVAL_EXTAB_TOKEN="$tok" EVAL_SPEND_LEDGER="$LG" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: the token of an UNENDED run whose lock is FREE (a crashed run) is REFUSED" 2 "$?" "$out" "REFUSING a paid cell"
withlock "$LG" python3 -I -B "$E/lib/ledger.py" end "$LG" "$tok" 0 1
out="$(withlock "$LG" rr "$X" EVAL_EXTAB_TOKEN="$tok" EVAL_SPEND_LEDGER="$LG" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: the token of an ENDED run is REFUSED" 2 "$?" "$out" "REFUSING a paid cell"
out="$(rr "$X" EVAL_UNBUDGETED_SINGLE_CELL=1 bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"; want "run.sh: EVAL_UNBUDGETED_SINGLE_CELL=1 without EVAL_PREREG is REFUSED" 2 "$?" "$out" "REFUSING a paid cell"
printf 'x: 1\n' >"$tmp/pr.yaml"
out="$(rr "$X" EVAL_UNBUDGETED_SINGLE_CELL=1 EVAL_PREREG="$tmp/pr.yaml" bash "$X/run.sh" --task "$RT" "${RA[@]}" --host claude)"
[[ "$out" == *"WARNING: EVAL_UNBUDGETED_SINGLE_CELL=1"* && "$out" == *GUARD-PASSED* && "$(python3 -I -B "$X/lib/ledger.py" prior "$(python3 -I -B "$X/lib/ledger.py" path "$tmp/pr.yaml")")" == "2.0000" ]] && pass "run.sh: EVAL_UNBUDGETED_SINGLE_CELL=1 + EVAL_PREREG warns and ledgers the cell at its max_budget_usd 2.00" || fail "run.sh unbudgeted" "$out"
out="$(cd "$here/../.." && bash "$E/run.sh" --task "$(dirname "$(ls "$E"/corpus/*/*/task.json | head -n 1)")" --arm skill --rep 1 --out "$tmp/r2.jsonl" --host claude 2>&1)"; want "run.sh (the real file, the real corpus): refused before anything starts" 2 "$?" "$out" "REFUSING a paid cell"
sed 's/if \[\[ \$preflight -eq 0 \&\& "\$host" != stub/if false \&\& [[ $preflight -eq 0 \&\& "$host" != stub/' "$E/run.sh" >"$tmp/run.m12.sh"; cmp -s "$E/run.sh" "$tmp/run.m12.sh" && fail "MUT:run-no-guard did not apply" ""
X="$(mkr r2 "$tmp/run.m12.sh")"; out="$(rr "$X" bash "$X/run.sh" --task "$X/corpus/prod-spec/t1" "${RA[@]}" --host claude)"
[[ "$out" == *GUARD-PASSED* ]] && pass "MUT:run-no-guard lets the direct real-corpus cell through (the refusal cases are RED on it)" || fail "MUT:run-no-guard still refused" "$out"
# --- 5. the ledger's hardening (validator NO-OK): one ledger per prereg whatever its spelling, symlinks, the run lock, crashed runs, torn lines, spent failure ---
export EVAL_SPEND_DIR_OVERRIDE=1   # the section-5 cases below point EVAL_SPEND_DIR at scratch dirs (section 6 proves the refusal without the ack)
SD="$tmp/sd"; LP="env EVAL_SPEND_DIR=$SD python3 -I -B $E/lib/ledger.py"
mutate() { python3 -I -B -c 'import sys;s=open(sys.argv[1]).read();open(sys.argv[4],"w").write(s.replace(sys.argv[2],sys.argv[3],1))' "$@"; }   # <src> <old> <new> <dst>: one literal replacement
# the ledger is keyed by the prereg's CONTENT (sha256 of its bytes) in ONE central state dir: spellings, a symlink, a HARD LINK and a COPY are ONE ledger
mkdir -p "$tmp/h/p" "$tmp/h/q"; printf 'x: 1\n' >"$tmp/h/p/pre.yaml"; ln -s "$tmp/h/p/pre.yaml" "$tmp/h/link.yaml"; ln "$tmp/h/p/pre.yaml" "$tmp/h/q/hard.yaml"; cp "$tmp/h/p/pre.yaml" "$tmp/h/q/copy.yaml"
a1="$(cd "$tmp/h/p" && $LP path pre.yaml)"; a2="$($LP path "$tmp/h/p/pre.yaml")"; a3="$($LP path "$tmp/h/link.yaml")"; a4="$(cd "$tmp/h" && $LP path ./p/../link.yaml)"
a5="$($LP path "$tmp/h/q/hard.yaml")"; a6="$($LP path "$tmp/h/q/copy.yaml")"
[[ -n "$a1" && "$a1" == "$a2" && "$a2" == "$a3" && "$a3" == "$a4" ]] && pass "ledger: relative, absolute, symlink and dotted spellings of ONE prereg give ONE ledger path" || fail "ledger path spellings" "$a1 | $a2 | $a3 | $a4"
[[ "$a5" == "$a1" && "$a6" == "$a1" ]] && pass "ledger: a HARD LINK and a COPY of the prereg give the SAME ledger (the cumulative cap does not reset)" || fail "ledger hard link / copy" "$a1 | $a5 | $a6"
if [[ -e "$tmp/h/p/PRE.YAML" ]]; then   # a case-insensitive filesystem (macOS APFS): the same file under another case
  a7="$($LP path "$tmp/h/p/PRE.YAML")"; [[ "$a7" == "$a1" ]] && pass "ledger: Pre.yaml / pre.yaml (same file, another case) give ONE ledger" || fail "ledger case spelling" "$a1 | $a7"
else pass "ledger: case spelling n/a on a case-sensitive filesystem (the copy case above is the same key: content)"; fi
printf 'x: 2\n' >"$tmp/h/p/edited.yaml"; a8="$($LP path "$tmp/h/p/edited.yaml")"
[[ -n "$a8" && "$a8" != "$a1" ]] && pass "ledger: an EDITED prereg (other bytes) starts a NEW ledger -- documented: a prereg is frozen by prereg.py, an edit is a visible change" || fail "ledger edited prereg" "$a1 | $a8"
tn="${tmp//\/\//\/}"   # TMPDIR may end in a slash
case "$a1" in "$tn"/sd/*.spend.jsonl) pass "ledger: the ledger sits in the central state dir, not beside the prereg" ;; *) fail "ledger central dir" "$a1" ;; esac
mutate "$E/lib/ledger.py" 'hashlib.sha256(f.read()).hexdigest()' 'hashlib.sha256(os.path.realpath(prereg).encode()).hexdigest()' "$tmp/hm1.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm1.py" && fail "MUT:path-keyed did not apply" ""
MP="env EVAL_SPEND_DIR=$tmp/sdm python3 -I -B $tmp/hm1.py"; m1="$($MP path "$tmp/h/p/pre.yaml")"; m2="$($MP path "$tmp/h/q/copy.yaml")"; m3="$($MP path "$tmp/h/q/hard.yaml")"
[[ "$m1" != "$m2" && "$m1" != "$m3" ]] && pass "MUT:path-keyed gives a fresh ledger to a copy and a hard link (the content-key case is RED on it)" || fail "MUT:path-keyed still one ledger" "$m1 | $m2 | $m3"
HL="$a1"
withlock "$HL" $LP begin "$HL" o 0 1 5 >"$tmp/h/tok1"; tok1="$(cat "$tmp/h/tok1")"
# a symlinked state dir / ledger / marker / lock is refused
mkdir -p "$tmp/rsd"; ln -s "$tmp/rsd" "$tmp/lsd"
out="$(env EVAL_SPEND_DIR="$tmp/lsd" python3 -I -B "$E/lib/ledger.py" path "$tmp/h/p/pre.yaml" 2>&1)"; want "ledger: a symlinked STATE DIR is REFUSED" 2 "$?" "$out" "is a symlink"
for k in jsonl started lock; do
  d="$tmp/sk-$k"; l="$(env EVAL_SPEND_DIR="$d" python3 -I -B "$E/lib/ledger.py" path "$tmp/h/p/pre.yaml")"; : >"$d/real"; ln -s "$d/real" "${l%.jsonl}.$k"; [[ $k == jsonl ]] && { rm -f "$l"; ln -s "$d/real" "$l"; }
  out="$(env EVAL_SPEND_DIR="$d" python3 -I -B "$E/lib/ledger.py" path "$tmp/h/p/pre.yaml" 2>&1)"; want "ledger: a symlinked $k file is REFUSED" 2 "$?" "$out" "is a symlink"
done
mutate "$E/lib/ledger.py" 'def nosym(ledger):' $'def nosym(ledger):\n    return' "$tmp/hm2.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm2.py" && fail "MUT:no-symlink-check did not apply" ""
out="$(env EVAL_SPEND_DIR="$tmp/sk-jsonl" python3 -I -B "$tmp/hm2.py" path "$tmp/h/p/pre.yaml" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:no-symlink-check accepts the symlinked ledger (the symlink cases are RED on it)" || fail "MUT:no-symlink-check still refused" "$out"
mutate "$E/lib/ledger.py" 'def state_dir():' $'def state_dir():\n    os.makedirs(os.environ["EVAL_SPEND_DIR"], exist_ok=True); return os.environ["EVAL_SPEND_DIR"]\ndef _old_state_dir():' "$tmp/hm7a.py"; mutate "$tmp/hm7a.py" 'if os.path.islink(os.path.dirname(ledger) or "."):' 'if False:' "$tmp/hm7.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm7.py" && fail "MUT:no-statedir-check did not apply" ""
out="$(env EVAL_SPEND_DIR="$tmp/lsd" python3 -I -B "$tmp/hm7.py" path "$tmp/h/p/pre.yaml" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:no-statedir-check accepts the symlinked state dir (the state-dir case is RED on it)" || fail "MUT:no-statedir-check still refused" "$out"
# a state dir on a network filesystem is refused (a fake `mount` on PATH says so); a local one passes
mkdir -p "$tmp/fb" "$tmp/nfsd" "$tmp/locd"; nreal="$(cd "$tmp/nfsd" && pwd -P)"; lreal="$(cd "$tmp/locd" && pwd -P)"
printf '#!/bin/sh\necho "srv:/export on %s type nfs4 (rw,relatime)"\necho "/dev/x on %s (apfs, local, journaled)"\n' "$nreal" "$lreal" >"$tmp/fb/mount"; chmod +x "$tmp/fb/mount"
out="$(env PATH="$tmp/fb:$PATH" EVAL_SPEND_DIR="$tmp/nfsd" python3 -I -B "$E/lib/ledger.py" path "$tmp/h/p/pre.yaml" 2>&1)"; want "ledger: a state dir on NFS is REFUSED (flock is not exclusive there)" 2 "$?" "$out" "network filesystem"
out="$(env PATH="$tmp/fb:$PATH" EVAL_SPEND_DIR="$tmp/locd" python3 -I -B "$E/lib/ledger.py" path "$tmp/h/p/pre.yaml" 2>&1)"; want "ledger: a state dir on a local filesystem passes the filesystem check" 0 "$?" "$out" "$tn/locd"
mutate "$E/lib/ledger.py" 'if t and netfs(t):' 'if False:' "$tmp/hm8.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm8.py" && fail "MUT:no-netfs-check did not apply" ""
out="$(env PATH="$tmp/fb:$PATH" EVAL_SPEND_DIR="$tmp/nfsd" python3 -I -B "$tmp/hm8.py" path "$tmp/h/p/pre.yaml" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:no-netfs-check accepts the NFS state dir (the network-filesystem case is RED on it)" || fail "MUT:no-netfs-check still refused" "$out"
# concurrent run: a second ext-ab on the same prereg is refused while the first holds the lock (the first is a stub run.sh that waits on a release file)
cat >"$tmp/hold-run.sh" <<'STUB'
#!/usr/bin/env bash
touch "$HOLD_UP"; for _ in $(seq 1 200); do [[ -e "$HOLD_GO" ]] && break; sleep 0.1; done
STUB
X="$(mkg c1)"; cp "$tmp/hold-run.sh" "$X/run.sh"
rm -f "$tmp/hold.up" "$tmp/hold.go"
( eb "$X" c1a.jsonl 50 HOLD_UP="$tmp/hold.up" HOLD_GO="$tmp/hold.go" >"$tmp/c1a.log" 2>&1 ) & c1pid=$!
for _ in $(seq 1 100); do [[ -e "$tmp/hold.up" ]] && break; kill -0 "$c1pid" 2>/dev/null || break; sleep 0.1; done
out="$(eb "$X" c1b.jsonl 50 HOLD_UP="$tmp/hold.up2" HOLD_GO="$tmp/hold.go")"
[[ "$out" == *"spend ledger lock"*"held"* && ! -e "$tmp/hold.up2" ]] && pass "ledger: a second concurrent run on one prereg is REFUSED (no model call, run.sh never started)" || fail "ledger concurrent second run" "$out"
touch "$tmp/hold.go"; wait "$c1pid"
# mutant: no lock taken -> the second run starts
mutate "$E/lib/ledger.py" 'raise Bad("another run of this preregistration holds the spend lock %s: refused (not queued)" % lk)' 'pass' "$tmp/hm6.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm6.py" && fail "MUT:no-lock did not apply" ""
X="$(mkg c2)"; cp "$tmp/hold-run.sh" "$X/run.sh"; cp "$tmp/hm6.py" "$X/lib/ledger.py"
rm -f "$tmp/hold.up" "$tmp/hold.up2" "$tmp/hold.go"
( eb "$X" c2a.jsonl 50 HOLD_UP="$tmp/hold.up" HOLD_GO="$tmp/hold.go" >/dev/null 2>&1 ) & c2pid=$!
for _ in $(seq 1 100); do [[ -e "$tmp/hold.up" ]] && break; kill -0 "$c2pid" 2>/dev/null || break; sleep 0.1; done
touch "$tmp/hold.go2"   # the mutant second run must not wait out the stub's 20 s poll: its release file exists up front
out="$(eb "$X" c2b.jsonl 1000 HOLD_UP="$tmp/hold.up2" HOLD_GO="$tmp/hold.go2")"; touch "$tmp/hold.go"; wait "$c2pid"
[[ -e "$tmp/hold.up2" ]] && pass "MUT:no-lock lets the second concurrent run start (the concurrency case is RED on it)" || fail "MUT:no-lock still refused" "$out"
# orphan: a begun run that never ended counts at its CAP (5), not its estimate (1); its token (lock free) is refused
[[ "$($LP prior "$HL")" == "5.0000" ]] && pass "ledger: an unended run counts at its CAP (5.00), not its estimate (1.00)" || fail "orphan counted at cap" "$($LP prior "$HL" 2>&1)"
$LP verify "$HL" "$tok1"; [[ $? -eq 2 ]] && pass "ledger: the token of an unended run whose lock is free is REFUSED" || fail "orphan token verifies" ""
withlock "$HL" $LP verify "$HL" "$tok1"; [[ $? -eq 0 ]] && pass "ledger: the same token verifies while a live process holds the lock" || fail "live token refused" ""
mutate "$E/lib/ledger.py" 'total += num(r.get("cap"), "run.cap")' 'total += num(r.get("est"), "run.est")' "$tmp/hm3.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm3.py" && fail "MUT:orphan-at-estimate did not apply" ""
[[ "$(python3 -I -B "$tmp/hm3.py" prior "$HL")" == "1.0000" ]] && pass "MUT:orphan-at-estimate counts the orphan at 1.00 (the orphan case is RED on it)" || fail "MUT:orphan-at-estimate unchanged" ""
mutate "$E/lib/ledger.py" 'return 0 if began and not ended and lock_held_elsewhere(lg) else 2' 'return 0 if began and not ended else 2' "$tmp/hm4.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm4.py" && fail "MUT:token-no-lock did not apply" ""
python3 -I -B "$tmp/hm4.py" verify "$HL" "$tok1"; [[ $? -eq 0 ]] && pass "MUT:token-no-lock verifies the orphan's token (the free-lock case is RED on it)" || fail "MUT:token-no-lock still refused" ""
# torn LAST line (no newline) -> a crashed run counted at the largest cap seen, with a warning; the next append replaces it and continues
printf '{"t": "run", "id": "zz", "ca' >>"$HL"
out="$($LP prior "$HL" 2>&1)"; [[ "$out" == *"torn"* && "$out" == *"10.0000"* ]] && pass "ledger: a torn LAST line counts as a crashed run at the largest cap (5) on top of the orphan (5): 10.00, with a warning" || fail "torn last line" "$out"
tok2="$(withlock "$HL" $LP begin "$HL" o2 0 1 5)"; [[ -n "$tok2" && "$($LP prior "$HL" 2>/dev/null)" == "15.0000" ]] && pass "ledger: the next begin continues past a torn tail (crash record replaces it): 15.00" || fail "torn tail continue" "$($LP prior "$HL" 2>&1)"
mutate "$E/lib/ledger.py" '            if last:' '            if False:' "$tmp/hm5.py"; cmp -s "$E/lib/ledger.py" "$tmp/hm5.py" && fail "MUT:torn-is-refusal did not apply" ""
printf '{"t": "run", "id": "yy", "ca' >>"$HL"; python3 -I -B "$tmp/hm5.py" prior "$HL" >/dev/null 2>&1; [[ $? -eq 2 ]] && pass "MUT:torn-is-refusal refuses a torn last line (the torn-tail case is RED on it)" || fail "MUT:torn-is-refusal still counted" ""
# torn MIDDLE line -> refusal
python3 - "$HL" <<'PY'
import sys
p = sys.argv[1]; L = open(p).read().split("\n")
good = [l for l in L if l.startswith('{"') and l.rstrip().endswith("}")]
open(p, "w").write(good[0] + "\n" + '{"t": "run", "id"' + "\n" + good[0] + "\n")
PY
out="$($LP prior "$HL" 2>&1)"; want "ledger: invalid JSON in a MIDDLE line stays a refusal" 2 "$?" "$out" "not a ledger record"
# an ORPHANED grandchild of run.sh must not keep a crashed run's lock (and token) alive: ext-ab starts run.sh with the lock fd closed (9>&-)
cat >"$tmp/orph-run.sh" <<'STUB'
#!/usr/bin/env bash
echo "$PPID" >"$ORPH_DIR/holder"; echo "$EVAL_EXTAB_TOKEN" >"$ORPH_DIR/token"
sleep 60 >/dev/null 2>&1 </dev/null & echo "$!" >"$ORPH_DIR/child"
for _ in $(seq 1 200); do [[ -e "$ORPH_DIR/go" ]] && break; sleep 0.1; done
STUB
orphan_case() { # <name> <ext-ab.sh to use> -> prints the exit code of `ledger.py verify` for the dead holder's token (2 = refused)
  local X O; X="$(mkg "$1" "$2")"; cp "$tmp/orph-run.sh" "$X/run.sh"; O="$tmp/orph-$1"; mkdir -p "$O"; rm -f "$O"/*
  ( eb "$X" "o-$1.jsonl" 50 ORPH_DIR="$O" >"$O/log" 2>&1 ) & local opid=$!
  for _ in $(seq 1 100); do [[ -s "$O/child" ]] && break; kill -0 "$opid" 2>/dev/null || break; sleep 0.1; done
  kill -9 "$(cat "$O/holder")" 2>/dev/null
  # await: the holder is dead (its flock released) before verify judges the token, up to 30s
  for _ in $(seq 300); do kill -0 "$(cat "$O/holder")" 2>/dev/null || break; sleep 0.1; done
  python3 -I -B "$X/lib/ledger.py" verify "$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")" "$(cat "$O/token")" >/dev/null 2>&1; echo $? >"$O/rc"
  touch "$O/go"; kill "$(cat "$O/child")" 2>/dev/null; wait 2>/dev/null; cat "$O/rc"; }
rc1="$(orphan_case o1 "$E/ext-ab.sh")"
[[ "$rc1" == 2 ]] && pass "ledger: the holder SIGKILLed while a background child of run.sh lives -> the crashed run's token is REFUSED" || fail "orphan child keeps the token valid" "rc=$rc1"
sed '/bash "\$here\/run.sh" --task/ s/ 9>&-//' "$E/ext-ab.sh" >"$tmp/ext-ab.m15.sh"; cmp -s "$E/ext-ab.sh" "$tmp/ext-ab.m15.sh" && fail "MUT:child-inherits-lock did not apply" ""
rc2="$(orphan_case o2 "$tmp/ext-ab.m15.sh")"
[[ "$rc2" == 0 ]] && pass "MUT:child-inherits-lock keeps the dead run's token valid through the orphan (the orphan case is RED on it)" || fail "MUT:child-inherits-lock still refused" "rc=$rc2"
# ext-ab finish: a `spent` failure records the run at its CAP (4.00), not delta 0
cat >"$tmp/f-run.sh" <<'STUB'
#!/usr/bin/env bash
echo "RAN" >&2
STUB
cat >"$tmp/f-spent.py" <<'SP'
import os, sys
if os.path.exists(os.environ["SPENT_BROKEN"]): sys.exit(1)
print("0.0000")
SP
X="$(mkg f1)"; cp "$tmp/f-run.sh" "$X/run.sh"; cp "$tmp/f-spent.py" "$X/lib/spent.py"
rm -f "$tmp/spent.broken"
out="$(eb "$X" f1a.jsonl 4.0 SPENT_BROKEN="$tmp/spent.broken")"
FL="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"; [[ "$(python3 -I -B "$X/lib/ledger.py" prior "$FL")" == "0.0000" ]] && pass "ext-ab finish: with spent working, the run ends at its real delta 0.00" || fail "finish baseline" "$out"
X="$(mkg f2)"; cp "$tmp/f-run.sh" "$X/run.sh"; cp "$tmp/f-spent.py" "$X/lib/spent.py"
touch "$tmp/spent.broken"; out="$(eb "$X" f2a.jsonl 4.0 SPENT_BROKEN="$tmp/spent.broken")"; rm -f "$tmp/spent.broken"
FL="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"; [[ "$(python3 -I -B "$X/lib/ledger.py" prior "$FL")" == "4.0000" ]] && pass "ext-ab finish: a failing spent records the run at its CAP (4.00), not 0" || fail "finish spent failure" "$out $(cat "$FL" 2>&1)"
mutate "$E/ext-ab.sh" 'fin="$(python3 -I -B -c' 'fin="$sp0"; : "$(python3 -I -B -c' "$tmp/ext-ab.m14.sh"
X="$(mkg f3 "$tmp/ext-ab.m14.sh")"; cp "$tmp/f-run.sh" "$X/run.sh"; cp "$tmp/f-spent.py" "$X/lib/spent.py"
touch "$tmp/spent.broken"; out="$(eb "$X" f3a.jsonl 4.0 SPENT_BROKEN="$tmp/spent.broken")"; rm -f "$tmp/spent.broken"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")")" == "0.0000" ]] && pass "MUT:finish-delta-0 records 0 on a spent failure (the finish case is RED on it)" || fail "MUT:finish-delta-0 unchanged" "$out"
# --- 6. an empty or other state dir cannot reset a prereg's spend: EVAL_SPEND_DIR needs the ack, the default dir's spend is added, and a TRACKED watermark floors the prior ---
noack() { ( unset EVAL_SPEND_DIR_OVERRIDE; "$@" ); }
wsha() { python3 -I -B "$1/lib/ledger.py" path "$1/prereg.yaml" 2>/dev/null | sed 's|.*/||; s|\..*||'; }
X="$(mkg w1)"; spendstub "$X"; out="$(noack eb "$X" w1a.jsonl 4.0)"
W1="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"; SH="$(wsha "$X")"
[[ "$out" == *"spent=2.0000"* && "$(python3 -I -B "$X/lib/ledger.py" prior "$W1")" == "2.0000" ]] && pass "watermark: run 1 in the default state dir spends 2.00" || fail "watermark run 1" "$out"
WM="$X/spend-watermarks.tsv"
[[ "$(grep -v "^#" "$WM" 2>&1)" =~ ^${SH}$'\t'2\.0000$'\t'[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && pass "watermark: the run wrote exactly one row sha256<TAB>usd<TAB>date (no paths, no secrets)" || fail "watermark row" "$(cat "$WM" 2>&1)"
# EVAL_SPEND_DIR without the ack is refused (ledger.py and through ext-ab.sh before any model call)
OV="$tmp/w1/ovd"; out="$(noack env EVAL_SPEND_DIR="$OV" python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml" 2>&1)"; want "override: EVAL_SPEND_DIR without EVAL_SPEND_DIR_OVERRIDE=1 is REFUSED (rc 2)" 2 "$?" "$out" "EVAL_SPEND_DIR_OVERRIDE=1"
out="$(noack eb "$X" w1b.jsonl 50 EVAL_SPEND_DIR="$OV")"; [[ "$out" == *"REFUSED"* && "$out" == *"EVAL_SPEND_DIR_OVERRIDE=1"* && "$out" != *STUBRAN* && ! -e "$OV" ]] && pass "override: ext-ab.sh with a fresh EVAL_SPEND_DIR and no ack is REFUSED, no model call, no dir made" || fail "override via ext-ab" "$out"
mutate "$E/lib/ledger.py" 'if not same_dir(d, dd) and os.environ.get("EVAL_SPEND_DIR_OVERRIDE") != "1":' 'if False:' "$tmp/wm1.py"; cmp -s "$E/lib/ledger.py" "$tmp/wm1.py" && fail "MUT:override-silent did not apply" ""
out="$(noack env EVAL_SPEND_DIR="$tmp/w1/ovm" python3 -I -B "$tmp/wm1.py" path "$X/prereg.yaml" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:override-silent accepts a fresh state dir without the ack (the refusal cases are RED on it)" || fail "MUT:override-silent still refused" "$out"
# with the ack: a warning, and the default dir's spend is ADDED to the new dir's (an override can never lower spend)
out="$(env EVAL_SPEND_DIR="$OV" EVAL_SPEND_DIR_OVERRIDE=1 python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml" 2>&1 >/dev/null)"
[[ "$out" == *WARNING* && "$out" == *"${OV/$tmp/$tn}"* && "$out" == *"prior spend for this prereg is USD 2.0000"* ]] && pass "override: with the ack it prints the dir, the default dir's prior spend (2.0000) and a warning" || fail "override warning" "$out"
OL="$(env EVAL_SPEND_DIR="$OV" EVAL_SPEND_DIR_OVERRIDE=1 python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml" 2>/dev/null)"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$OL")" == "2.0000" ]] && pass "override: the empty override dir's prior includes the default dir's spend (2.0000, not 0)" || fail "override prior" "$OL"
out="$(eb "$X" w1c.jsonl 4.0 EVAL_SPEND_DIR="$OV")"; [[ "$out" == *"prior spend USD 2.00 + p90 estimate USD 2.40 exceeds the run cap USD 4.00"* && "$out" != *STUBRAN* ]] && pass "override: a run under the ack into a fresh dir is still REFUSED by the cap (2.00 + 2.40 > 4.00)" || fail "override gate" "$out"
mutate "$E/lib/ledger.py" '        total += prior_plain(os.path.join(default_dir(), os.path.basename(ledger)), fallback)' '        pass' "$tmp/wm2.py"; cmp -s "$E/lib/ledger.py" "$tmp/wm2.py" && fail "MUT:default-not-added did not apply" ""
mkdir -p "$tmp/wm2/lib"; cp "$tmp/wm2.py" "$tmp/wm2/lib/ledger.py"; cp -R "$X/.spend" "$tmp/wm2/.spend"; : >"$tmp/wm2/spend-watermarks.tsv"
[[ "$(python3 -I -B "$tmp/wm2/lib/ledger.py" prior "$OL")" == "0.0000" ]] && pass "MUT:default-not-added gives the override dir prior 0 (the override-prior case is RED on it)" || fail "MUT:default-not-added unchanged" ""
# the watermark: an EMPTY state dir (default dir wiped) cannot reset spend for a prereg whose watermark is in git
rm -rf "$X/.spend"; out="$(noack eb "$X" w1d.jsonl 4.0)"
[[ "$out" == *"prior spend USD 2.00 + p90 estimate USD 2.40 exceeds the run cap USD 4.00"* && "$out" != *STUBRAN* ]] && pass "watermark: with the state dir EMPTY the gate still sees prior = watermark 2.00 and REFUSES" || fail "watermark empty dir" "$out"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$W1")" == "2.0000" ]] && pass "watermark: prior of a missing ledger = the watermark (2.0000)" || fail "watermark prior" ""
sed 's/    return max(total, wm_prior(ledger))/    return total/' "$E/lib/ledger.py" >"$tmp/wm3.py"; cmp -s "$E/lib/ledger.py" "$tmp/wm3.py" && fail "MUT:watermark-ignored did not apply" ""
X3="$(mkg w3)"; spendstub "$X3"; cp "$tmp/wm3.py" "$X3/lib/ledger.py"; noack eb "$X3" w3a.jsonl 4.0 >/dev/null; rm -rf "$X3/.spend"; out="$(noack eb "$X3" w3b.jsonl 4.0)"
[[ "$out" == *STUBRAN* ]] && pass "MUT:watermark-ignored lets an empty state dir spend again (the watermark cases are RED on it)" || fail "MUT:watermark-ignored still refused" "$out"
# the watermark only rises: a higher row stays, a second prereg is a second sorted row, an edited prereg (even CRLF) is a NEW ledger and a NEW row
printf '%s\t5.0000\t2026-12-01\n' "$SH" >"$WM"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$W1")" == "5.0000" ]] && python3 -I -B "$X/lib/ledger.py" watermark "$W1" && [[ "$(grep -v "^#" "$WM" | cut -f2)" == "5.0000" ]] && pass "watermark: a higher row is never lowered by a run that recorded less" || fail "watermark never lowers" "$(cat "$WM")"
sed 's/$/\r/' "$X/prereg.yaml" >"$X/prereg-crlf.yaml"; CL="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg-crlf.yaml")"
[[ "$CL" != "$W1" && "$(python3 -I -B "$X/lib/ledger.py" prior "$CL")" == "0.0000" ]] && python3 -I -B "$X/lib/ledger.py" watermark "$CL" && [[ "$(grep -vc "^#" "$WM")" == 2 && "$(grep -v "^#" "$WM" | cut -f1)" == "$(grep -v "^#" "$WM" | cut -f1 | sort)" ]] && pass "watermark: CRLF/whitespace edits of the prereg start a NEW ledger AND a NEW sorted watermark row (both visible in git)" || fail "watermark crlf" "$(cat "$WM")"
printf 'garbage\n' >"$WM"; out="$(python3 -I -B "$X/lib/ledger.py" prior "$W1" 2>&1)"; want "watermark: a malformed spend-watermarks.tsv is REFUSED (fail closed)" 2 "$?" "$out" "malformed"
# --- 7. validator gaps: the default dir spelled differently, an existing ledger under no ack, malformed watermark rows, a crash's stray temp file ---
X="$(mkg w7)"; spendstub "$X"; noack eb "$X" w7a.jsonl 4.0 >/dev/null; W7="$(python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml")"; WM="$X/spend-watermarks.tsv"
for sp in "$X/lib/../.spend/" "$X/lib/../.spend" "$X/.spend//" "$X/./.spend"; do
  out="$(noack env EVAL_SPEND_DIR="$sp" python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml" 2>&1)"; rc=$?
  [[ $rc -eq 0 && "$out" == "$W7" && "$out" != *WARNING* && "$out" != *REFUSED* ]] && pass "default dir spelled '${sp#$X}' is accepted with no override and no warning" || fail "default dir spelled '${sp#$X}' (rc $rc)" "$out"
done
sed 's/    return os.path.realpath(a) == os.path.realpath(b)/    return False/' "$E/lib/ledger.py" >"$tmp/w7m1.py"; cmp -s "$E/lib/ledger.py" "$tmp/w7m1.py" && fail "MUT:samedir-false did not apply" ""
out="$(noack env EVAL_SPEND_DIR="$X/lib/../.spend/" python3 -I -B "$tmp/w7m1.py" path "$X/prereg.yaml" 2>&1)"; [[ $? -eq 2 ]] && pass "MUT:samedir-false refuses the default dir spelled differently (the spelling cases are RED on it)" || fail "MUT:samedir-false still accepted" "$out"
# a non-default dir that ALREADY holds a ledger, no ack: refused, ledger untouched
OD="$tmp/w7/od"; mkdir -p "$OD"; cp "$W7" "$OD/"; b4="$(cksum <"$OD/$(basename "$W7")")"
out="$(noack env EVAL_SPEND_DIR="$OD" python3 -I -B "$X/lib/ledger.py" path "$X/prereg.yaml" 2>&1)"; want "non-default dir holding a ledger, no ack: REFUSED (rc 2)" 2 "$?" "$out" "EVAL_SPEND_DIR_OVERRIDE=1"
[[ "$(cksum <"$OD/$(basename "$W7")")" == "$b4" && "$(ls "$OD" | wc -l | tr -d ' ')" == 1 ]] && pass "non-default dir holding a ledger, no ack: the ledger is untouched" || fail "ledger touched on refusal" "$(ls "$OD")"
out="$(noack env EVAL_SPEND_DIR="$OD" python3 -I -B "$tmp/wm1.py" path "$X/prereg.yaml" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:override-silent accepts the non-default dir holding a ledger (the case above is RED on it)" || fail "MUT:override-silent refused" "$out"
# malformed watermark rows: each refused rc 2 "fail closed"
H7="$(wsha "$X")"
for bad in "$(printf '%s\t-1.0000\t2026-12-01' "$H7")" "$(printf '%s\t1e9\t2026-12-01' "$H7")" "$(printf '%s\tNaN\t2026-12-01' "$H7")" \
           "$(printf '%s\t\t2026-12-01' "$H7")" "$(printf '%s\t1.0000\t2026-12-01\textra' "$H7")"; do
  printf '%s\n' "$bad" >"$WM"; out="$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)"; rc=$?; want "watermark row '$(printf '%s' "$bad" | cut -f2- | tr '\t' '|')' is REFUSED (fail closed)" 2 "$rc" "$out" "fail closed"
done
mutate "$E/lib/ledger.py" ' or not re.fullmatch(r"[0-9]+(\.[0-9]+)?", f[1])' '' "$tmp/w7m2.py"; cmp -s "$E/lib/ledger.py" "$tmp/w7m2.py" && fail "MUT:usd-unchecked did not apply" ""
for v in -1.0000 NaN 1e9; do
  printf '%s\t%s\t2026-12-01\n' "$H7" "$v" >"$WM"; out="$(python3 -I -B "$tmp/w7m2.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:usd-unchecked accepts a '$v' watermark (the malformed-row cases are RED on it)" || fail "MUT:usd-unchecked still refused $v" "$out"
done
mutate "$E/lib/ledger.py" 'len(f) != 3 or ' '' "$tmp/w7m3.py"; cmp -s "$E/lib/ledger.py" "$tmp/w7m3.py" && fail "MUT:columns-unchecked did not apply" ""
printf '%s\t1.0000\t2026-12-01\textra\n' "$H7" >"$WM"; out="$(python3 -I -B "$tmp/w7m3.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:columns-unchecked accepts an extra column (the extra-column case is RED on it)" || fail "MUT:columns-unchecked still refused" "$out"
# a crash's stray spend-watermarks.tsv.tmp.<pid>: never read, removed by the next write
printf '%s\t2.0000\t2026-12-01\n' "$H7" >"$WM"; printf 'garbage not a row\n' >"$WM.tmp.99999"
[[ "$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)" == "2.0000" ]] && pass "stray temp file: the reader ignores it (prior unchanged, no refusal)" || fail "stray temp read" ""
python3 -I -B "$X/lib/ledger.py" watermark "$W7"; [[ ! -e "$WM.tmp.99999" && "$(grep -vc '^#' "$WM")" == 1 ]] && pass "stray temp file: the next watermark write removes it and the table is intact" || fail "stray temp lingered" "$(find "$X" -maxdepth 1 -name "*tmp*" -exec basename {} +)"
printf 'x\n' >"$WM.tmp.99999"; mutate "$E/lib/ledger.py" 'os.unlink(stale)' 'pass' "$tmp/w7m4.py"; cmp -s "$E/lib/ledger.py" "$tmp/w7m4.py" && fail "MUT:no-stale-cleanup did not apply" ""
python3 -I -B "$tmp/w7m4.py" watermark "$W7"; [[ -e "$WM.tmp.99999" ]] && pass "MUT:no-stale-cleanup leaves the stray temp file (the cleanup case is RED on it)" || fail "MUT:no-stale-cleanup still cleaned" ""
git -C "$here/../.." check-ignore -q benchmarks/eval/spend-watermarks.tsv.tmp.4242 && pass ".gitignore covers spend-watermarks.tsv.tmp.<pid>" || fail ".gitignore misses the watermark temp file" ""
# --- 8. p385 round 3: the stale-temp sweep is only the writer's own .tmp.<pid>; more refused/accepted watermark spellings; a symlinked table ---
printf '%s\t2.0000\t2026-12-01\n' "$H7" >"$WM"
for nm in notes "" 12a; do printf 'user data\n' >"$WM.tmp.$nm"; done; printf 'x\n' >"$WM.tmp.123"
python3 -I -B "$X/lib/ledger.py" watermark "$W7"
[[ ! -e "$WM.tmp.123" ]] && pass "stray temp: .tmp.123 (the writer's own form) is removed" || fail "stray .tmp.123 lingered" ""
for nm in notes "" 12a; do [[ "$(cat "$WM.tmp.$nm" 2>&1)" == "user data" ]] && pass "stray temp: a user file '.tmp.$nm' survives the sweep" || fail "user file .tmp.$nm was deleted" ""; done
rm -f "$WM.tmp.notes" "$WM.tmp." "$WM.tmp.12a"
mutate "$E/lib/ledger.py" '            if not re.fullmatch(r"\.tmp\.[0-9]+", stale[len(p):]):' '            if False:' "$X/lib/ledger_m1.py"; cmp -s "$E/lib/ledger.py" "$X/lib/ledger_m1.py" && fail "MUT:sweep-any-suffix did not apply" ""
for nm in notes "" 12a; do printf 'user data\n' >"$WM.tmp.$nm"; done
python3 -I -B "$X/lib/ledger_m1.py" watermark "$W7"; [[ ! -e "$WM.tmp.notes" && ! -e "$WM.tmp." && ! -e "$WM.tmp.12a" ]] && pass "MUT:sweep-any-suffix deletes user files (the survival cases are RED on it)" || fail "MUT:sweep-any-suffix still spared them" ""
rm -f "$WM.tmp.notes" "$WM.tmp." "$WM.tmp.12a"
if git -C "$here/../.." check-ignore -q benchmarks/eval/spend-watermarks.tsv.tmp.notes; then fail ".gitignore still hides a non-pid .tmp.notes file" ""; else pass ".gitignore does not cover spend-watermarks.tsv.tmp.notes"; fi
# value spellings: refused rc 2 "malformed"; 0 and 00.5 accepted
for v in inf -0 1e-9 +1 " 1 " "$(printf '\xd9\xa1')"; do
  printf '%s\t%s\t2026-12-01\n' "$H7" "$v" >"$WM"; out="$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)"; rc=$?; want "watermark value '$v' is REFUSED (malformed)" 2 "$rc" "$out" "malformed"
  out="$(python3 -I -B "$tmp/w7m2.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:usd-unchecked accepts the value '$v' (the case above is RED on it)" || fail "MUT:usd-unchecked still refused '$v'" "$out"
done
for v in 0 00.5; do
  printf '%s\t%s\t2026-12-01\n' "$H7" "$v" >"$WM"; out="$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "watermark value '$v' is accepted" || fail "watermark value '$v' refused" "$out"
done
# a symlinked spend-watermarks.tsv is refused (rc 2), by the reader AND the writer, and the target is never written through
printf '%s\t2.0000\t2026-12-01\n' "$H7" >"$tmp/wmtarget.tsv"; rm -f "$WM"; ln -s "$tmp/wmtarget.tsv" "$WM"; b4="$(cksum <"$tmp/wmtarget.tsv")"
out="$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)"; want "a symlinked spend-watermarks.tsv is REFUSED on read (rc 2)" 2 "$?" "$out" "symlink"
out="$(python3 -I -B "$X/lib/ledger.py" watermark "$W7" 2>&1)"; want "a symlinked spend-watermarks.tsv is REFUSED on write (rc 2)" 2 "$?" "$out" "symlink"
[[ -L "$WM" && "$(cksum <"$tmp/wmtarget.tsv")" == "$b4" ]] && pass "symlinked watermark table: link and target untouched" || fail "symlinked watermark table was written through or replaced" ""
mutate "$E/lib/ledger.py" '    if os.path.islink(wm_path()):' '    if False:' "$X/lib/ledger_m2a.py"; mutate "$X/lib/ledger_m2a.py" 'os.O_RDONLY | os.O_NOFOLLOW)   #' 'os.O_RDONLY)   #' "$X/lib/ledger_m2.py"; cmp -s "$E/lib/ledger.py" "$X/lib/ledger_m2.py" && fail "MUT:wm-symlink-followed did not apply" ""
out="$(python3 -I -B "$X/lib/ledger_m2.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:wm-symlink-followed reads through the link (the symlink case is RED on it)" || fail "MUT:wm-symlink-followed still refused" "$out"
rm -f "$WM"
# --- 9. p385 round 4: ASCII-only validation regexes, the watermark open is O_NOFOLLOW, glob metacharacters in a stray name ---
printf '%s\t2.0000\t2026-12-01\n' "$H7" >"$WM"
ar="$(printf '\xd9\xa1\xd9\xa2\xd9\xa3')"; sp='[1]'; st='*'
for nm in "$ar" "$sp" "$st"; do printf 'user data\n' >"$WM.tmp.$nm"; done
python3 -I -B "$X/lib/ledger.py" watermark "$W7"
for nm in "$ar" "$sp" "$st"; do [[ "$(cat "$WM.tmp.$nm" 2>&1)" == "user data" ]] && pass "stray temp: a user file '.tmp.$nm' survives the sweep (non-ASCII digits, [ and * are not a pid)" || fail "user file .tmp.$nm was deleted" ""; done
mutate "$E/lib/ledger.py" 'r"\.tmp\.[0-9]+"' 'r"\.tmp\.\d+"' "$X/lib/ledger_m3.py"; cmp -s "$E/lib/ledger.py" "$X/lib/ledger_m3.py" && fail "MUT:tmp-unicode-digits did not apply" ""
python3 -I -B "$X/lib/ledger_m3.py" watermark "$W7"; [[ ! -e "$WM.tmp.$ar" ]] && pass "MUT:tmp-unicode-digits (back to \\d) deletes the non-ASCII-digit file (the survival case is RED on it)" || fail "MUT:tmp-unicode-digits still spared it" ""
for nm in "$ar" "$sp" "$st"; do rm -f "$WM.tmp.$nm"; done
printf '%s\t2.0000\t%s\n' "$H7" "$(printf '\xd9\xa2\xd9\xa0\xd9\xa2\xd9\xa6-12-20')" >"$WM"; out="$(python3 -I -B "$X/lib/ledger.py" prior "$W7" 2>&1)"; want "a non-ASCII-digit watermark date is REFUSED (malformed)" 2 "$?" "$out" "malformed"
mutate "$E/lib/ledger.py" 'r"[0-9]{4}-[0-9]{2}-[0-9]{2}", f[2]' 'r"\d{4}-\d{2}-\d{2}", f[2]' "$X/lib/ledger_m4.py"; cmp -s "$E/lib/ledger.py" "$X/lib/ledger_m4.py" && fail "MUT:date-unicode-digits did not apply" ""
out="$(python3 -I -B "$X/lib/ledger_m4.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:date-unicode-digits accepts the non-ASCII date (the case above is RED on it)" || fail "MUT:date-unicode-digits still refused" "$out"
# the open itself refuses a link (no check-then-open window): with the islink pre-check removed the symlink is still refused
rm -f "$WM"; ln -s "$tmp/wmtarget.tsv" "$WM"
out="$(python3 -I -B "$X/lib/ledger_m2a.py" prior "$W7" 2>&1)"; want "symlinked watermark table: refused by O_NOFOLLOW alone (pre-check removed)" 2 "$?" "$out" "symlink"
out="$(python3 -I -B "$X/lib/ledger_m2.py" prior "$W7" 2>&1)"; [[ $? -eq 0 ]] && pass "MUT:no-precheck-no-nofollow reads through the link (the O_NOFOLLOW case is RED on it)" || fail "MUT:no-precheck-no-nofollow still refused" "$out"
rm -f "$WM"
# --- 10. p385 round 5: every numeric CLI value goes through prereg.ascii_num (ASCII digits only; no sign, space, inf, nan, exponent, non-ASCII digit) ---
# all fields are non-negative USD amounts or counts, so a sign is never accepted ("+5" and "-0" included); "5." and ".5" are refused too
ar3="$(printf '\xd9\xa1\xd9\xa2\xd9\xa3')"; ar15="$(printf '\xd9\xa1.\xd9\xa5')"
mkdir -p "$tmp/nm/lib"; cp "$E"/lib/*.py "$tmp/nm/lib/"; mutate "$E/lib/prereg.py" 'if not isinstance(s, str) or not re.fullmatch(r"[0-9]+" if integer else r"[0-9]+(\.[0-9]+)?", s, re.ASCII):' 'if False:' "$tmp/nm/lib/prereg.py"; cmp -s "$E/lib/prereg.py" "$tmp/nm/lib/prereg.py" && fail "MUT:ascii-gate-bypassed did not apply" ""
mutate "$E/lib/ledger.py" 'if not isinstance(s, str) or not re.fullmatch(r"[0-9]+" if integer else r"[0-9]+(\.[0-9]+)?", s, re.ASCII):' 'if False:' "$tmp/nm/lib/ledger.py"; cmp -s "$E/lib/ledger.py" "$tmp/nm/lib/ledger.py" && fail "MUT:ascii-gate-bypassed (ledger) did not apply" ""
# the three copies of the helper are byte-identical (they are copies only because the suite runs each file stand-alone)
h() { python3 -I -B -c 'import re,sys;print(re.search(r"def ascii_num\(.*?\n    return v\n",open(sys.argv[1]).read(),re.S).group(0))' "$1" | cksum; }
[[ "$(h "$E/lib/prereg.py")" == "$(h "$E/lib/ledger.py")" && "$(h "$E/lib/prereg.py")" == "$(h "$E/lib/spent.py")" ]] && pass "ascii_num is byte-identical in prereg.py, ledger.py and spent.py" || fail "ascii_num copies differ" ""
for v in "$ar3" inf nan " 5" "+5" -0 5. 1e3; do
  out="$(python3 -I -B "$E/lib/prereg.py" check "$tmp/none.yaml" --n "$v" 2>&1)"; want "prereg --n '$v' is REFUSED (rc 2)" 2 "$?" "$out" "--n"
  [[ "$v" == "$ar3" || "$v" == " 5" || "$v" == "+5" || "$v" == -0 ]] || continue   # the spellings int() itself would still take: only those prove the gate (inf/nan/5./1e3 die in int() anyway)
  out="$(python3 -I -B "$tmp/nm/lib/prereg.py" check "$tmp/none.yaml" --n "$v" 2>&1)"; [[ $? -ne 2 ]] && pass "MUT:ascii-gate-bypassed no longer refuses --n '$v' (the case above is RED on it)" || fail "MUT:ascii-gate-bypassed still refused --n '$v'" "$out"
done
out="$(python3 -I -B "$E/lib/prereg.py" check "$tmp/none.yaml" --n 5 2>&1)"; [[ $? -ne 2 ]] && pass "prereg --n 5 passes the number gate (fails later on the missing file, not rc 2)" || fail "prereg --n 5 refused as a number" "$out"
for v in "$ar15" "$ar3" inf nan " 5" "+5"; do
  out="$(python3 -I -B "$E/lib/ledger.py" single "$tmp/nx.spend.jsonl" t "$v" 2>&1)"; want "ledger single cap '$v' is REFUSED (rc 2)" 2 "$?" "$out" "max-budget-usd"
  out="$(python3 -I -B "$E/lib/ledger.py" prior "$tmp/nx.spend.jsonl" "$v" 2>&1)"; want "ledger prior fallback-cap '$v' is REFUSED (rc 2)" 2 "$?" "$out" "fallback-cap"
  out="$(python3 -I -B "$E/lib/ledger.py" begin "$tmp/nx.spend.jsonl" o "$v" 1 1 2>&1)"; want "ledger begin start-spent '$v' is REFUSED (rc 2)" 2 "$?" "$out" "start-spent"
  out="$(python3 -I -B "$E/lib/ledger.py" begin "$tmp/nx.spend.jsonl" o 1 "$v" 1 2>&1)"; want "ledger begin p90-est '$v' is REFUSED (rc 2)" 2 "$?" "$out" "p90-est"
  out="$(python3 -I -B "$E/lib/ledger.py" end "$tmp/nx.spend.jsonl" tok 1 "$v" 2>&1)"; want "ledger end final-spent '$v' is REFUSED (rc 2)" 2 "$?" "$out" "final-spent"
  out="$(python3 -I -B "$E/estimate_cost.py" gate "$tmp/none.yaml" "$tmp/none.jsonl" --run-cap 5 --cap "$v" 2>&1)"; want "estimate_cost --cap '$v' is REFUSED (rc 2)" 2 "$?" "$out" "--cap must be"
  out="$(python3 -I -B "$E/lib/spent.py" "$tmp/none.jsonl" "t=$v" 2>&1)"; want "spent.py cap '$v' is REFUSED (rc 2)" 2 "$?" "$out" "REFUSED"
done
for v in 5 0.5; do
  out="$(python3 -I -B "$E/lib/ledger.py" single "$tmp/nx$v.spend.jsonl" t "$v" 2>&1)"; [[ "$out" != *max-budget-usd* ]] && pass "ledger single cap '$v' passes the number gate" || fail "ledger single cap '$v' refused as a number" "$out"
  out="$(python3 -I -B "$E/lib/spent.py" "$tmp/none.jsonl" "t=$v" 2>&1)"; [[ "$out" != *REFUSED* ]] && pass "spent.py cap '$v' passes the number gate" || fail "spent.py cap '$v' refused as a number" "$out"
done
out="$(python3 -I -B "$tmp/nm/lib/ledger.py" single "$tmp/nx2.spend.jsonl" t "$ar15" 2>&1)"; [[ "$out" != *max-budget-usd* ]] && pass "MUT:ascii-gate-bypassed lets a non-ASCII cap through the ledger (the ledger case is RED on it)" || fail "MUT:ascii-gate-bypassed still refused the ledger cap" "$out"
rm -rf "$tmp/nm"
echo "$ok ok, $failed failed"; [[ $failed -eq 0 && $ok -gt 0 ]]
