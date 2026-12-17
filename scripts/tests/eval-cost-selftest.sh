#!/usr/bin/env bash
# eval-cost-selftest.sh -- proves benchmarks/eval/estimate_cost.py (per-family cost estimate + prereg checker) and the cost-unknown rule of
# ext-ab.sh (lib/spent.py: a cell with a missing/None cost counts as its per-cell cap, never 0). Hermetic: synthetic rows, a stubbed run.sh, no model.
# Mutations (copies of the subject): MUT:flat-mean (the p90 estimate computed from the mean) must make the under-estimate case pass -> the case goes RED;
# MUT:none-is-zero (a None cost counted as 0) must break the cap case and let ext-ab start a cell past the cap.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; hand-computed numbers on a synthetic fixture (see the comments at the fixture)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E="$here/../../benchmarks/eval"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/eval-cost-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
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
sp() { python3 -I -B "${SP:-$E/lib/spent.py}" "$tmp/s.jsonl" t1=2.0 t2=1.5 "$@"; }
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
echo "$ok ok, $failed failed"; [[ $failed -eq 0 && $ok -gt 0 ]]
