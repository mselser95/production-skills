#!/usr/bin/env bash
# run-prereg-selftest.sh -- proves benchmarks/eval/run-prereg.sh (+ lib/prereg_run.py): refuses on a digest mismatch and inside a sandbox, runs the pairs in the
# prereg's order (the first arm alternates per pair), stops early on a sequential-McNemar decision at a look, stops before a cell that would pass the spend cap,
# resumes from the append-only log without re-paying a cell, aborts if the log's first bytes change, re-runs a verdictless cell once and then skips its pair.
# Hermetic: a scratch copy of the eval tree with 6 throwaway tasks, a STUB `claude` on PATH (canned answer and cost per task and arm; the stub run.sh calls
# it and writes the row), no model, no network. The looks of the scratch copy of sequential_mcnemar.py are patched to (2, 3, 4, 100) with bounds (0.51, 0.3, 0.2,
# 0.0599) and futility {2: 0, 3: 1}, so a decision is reachable in 4 cells; the real design is proven by sequential-mcnemar-selftest. Graders are never run
# (the stub run.sh grades by the canned answer); EVAL_IMPL_SANDBOX=0 EVAL_OPS_SANDBOX=0 are exported anyway for any grader a copy could reach.
# Mutations (each applied to a scratch copy of the subject, the SAME case re-run, its exact outcome signature must differ -> prints MUTATION-RED <name>):
# digest-check removed | duplicate-label check removed | early-stop removed | cap-check removed | done-cell skip removed | append-only check removed | sandbox probe ignored | arm rotation removed.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the outcomes are hand-derived from the stub tables at each case
# shellcheck disable=SC2015,SC2016
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E="$here/../../benchmarks/eval"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/run-prereg-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
export EVAL_IMPL_SANDBOX=0 EVAL_OPS_SANDBOX=0
ok=0 failed=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { failed=$((failed + 1)); echo "FAIL $1: $(printf '%s' "${2:-}" | tail -n 3 | cut -c1-240)"; }

# ---- the scratch tree -------------------------------------------------------------------------------------------------------------------------------------
T="$tmp/tree/benchmarks/eval"; mkdir -p "$T/lib" "$tmp/bin"
cp "$E"/lib/*.py "$T/lib/"; cp "$E/run-prereg.sh" "$T/"; cp "$E/sequential_mcnemar.py" "$T/"; : >"$T/spend-watermarks.tsv"
python3 -I -B - "$T/sequential_mcnemar.py" <<'PY'
import sys
p = sys.argv[1]; t = open(p).read()
for a, b in (("LOOKS = (25, 50, 75, 100)", "LOOKS = (2, 3, 4, 100)"), ("BOUNDS = (0.0007, 0.0075, 0.0225, 0.0599)", "BOUNDS = (0.51, 0.3, 0.2, 0.0599)"),
             ("FUTILITY = {25: 0, 50: 1}", "FUTILITY = {2: 0, 3: 1}")):
    assert a in t, a
    t = t.replace(a, b)
open(p, "w").write(t)
PY
printf '#!/usr/bin/env bash\necho ok\n' >"$T/lib/authcheck.sh"
for i in 1 2 3 4 5 6; do d="$T/corpus/prod-spec/t$i"; mkdir -p "$d/controls"
  echo '{"id": "t'$i'", "skill": "prod-spec", "max_budget_usd": 1.0, "language": "python"}' >"$d/task.json"; echo '#!/bin/sh' >"$d/grade.sh"; echo p >"$d/controls/positive.md"; echo n >"$d/controls/negative.md"; done
python3 -I -B "$T/lib/prereg.py" template "$T/corpus" "h" arm 1 claude 2026-12-21 prod-spec/t1 prod-spec/t2 prod-spec/t3 prod-spec/t4 prod-spec/t5 prod-spec/t6 \
  | sed -e 's/^arms: .*/arms: [skill, ext-superpowers]/' -e 's/^graders:/cost_estimate_usd: 3.0\ncost_arms: 2\ngraders:/' >"$T/prereg.yaml"
mkdir -p "$tmp/ext/skills"
cat >"$T/run.sh" <<'STUB'
#!/usr/bin/env bash
# the stub run.sh: verifies the run token like the real guard, calls the STUB claude on PATH, writes a row of run.sh's shape
o="" task="" arm=""
while [[ $# -gt 0 ]]; do case "$1" in --out) o="$2" ;; --task) task="$2" ;; --arm) arm="$2" ;; esac; shift; done
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 -I -B "$here/lib/ledger.py" verify "$EVAL_SPEND_LEDGER" "$EVAL_EXTAB_TOKEN" || { echo "stub run.sh: REFUSING (no begun run)" >&2; exit 2; }
id="$(basename "$task")"
echo "$id $arm" >>"$STUB_CALLS"
n="$(wc -l <"$STUB_CALLS" | tr -d ' ')"
ans="$(STUB_TASK="$id" STUB_ARM="$arm" claude -p "x")" || exit 2
res="${ans%%|*}" cost="${ans##*|}"
bp=false; [[ "$res" == PASS ]] && bp=true
if [[ "${STUB_ERR_CELL:-}" == "$id:$arm" ]]; then
  printf '{"task": "%s", "skill": "prod-spec", "arm": "%s", "rep": 1, "cost_usd": %s, "metrics": {}, "error": "stub-host-error", "pass": false}\n' "$id" "$arm" "$cost" >>"$o"
else
  printf '{"task": "%s", "skill": "prod-spec", "arm": "%s", "rep": 1, "cost_usd": %s, "metrics": {"behaviour_pass": %s}}\n' "$id" "$arm" "$cost" "$bp" >>"$o"
fi
if [[ "${STUB_CLOBBER_AT:-0}" == "$n" ]]; then sed -i.bak '1s/^{/ {/' "$o"; rm -f "$o.bak"; fi   # a stray edit of the log's first line
exit 0
STUB
cat >"$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
# the stub claude: a canned answer "PASS|FAIL<TAB-less>|cost" per (task, arm) from $STUB_TABLE (lines: <task> <arm> <0|1> <cost>); default skill passes, ext fails, USD 0.25
res=0; [[ "${STUB_ARM:-}" == skill ]] && res=1; cost=0.25
if [[ -n "${STUB_TABLE:-}" && -f "$STUB_TABLE" ]]; then
  while read -r t a r c; do [[ "$t" == "${STUB_TASK:-}" && "$a" == "${STUB_ARM:-}" ]] && { res="$r"; cost="$c"; }; done <"$STUB_TABLE"
fi
if [[ "$res" == 1 ]]; then echo "PASS|$cost"; else echo "FAIL|$cost"; fi
STUB
chmod +x "$tmp/bin/claude" "$T/run.sh" "$T/lib/authcheck.sh" "$T/run-prereg.sh"
TRUE="$(command -v true)"; FALSE="$(command -v false)"

# ---- one case = a fresh log/ledger in a tree, the stub table, the run; the outcome signature is "rc calls verdict-code" ---------------------------------
# run_case <tree-eval-dir> <name> <cap> <table-lines...> ; env STUB_* / RUN_PREREG_SANDBOX_PROBE set by the caller. Sets OUT RC CALLS SIG.
run_case() {
  local X="$1" name="$2" cap="$3"; shift 3
  CALLS="$tmp/calls.$name"; : >"$CALLS"; printf '%s\n' "$@" >"$tmp/table.$name"
  [[ -n "${KEEP:-}" ]] || { rm -rf "$X/.spend" "$X/results"; : >"$X/spend-watermarks.tsv"; }
  OUT="$(cd "$X" && env PATH="$tmp/bin:$PATH" EVAL_LIVE=1 STUB_CALLS="$CALLS" STUB_TABLE="$tmp/table.$name" RUN_PREREG_SANDBOX_PROBE="${PROBE:-$TRUE}" \
        bash "$X/run-prereg.sh" "$X/prereg.yaml" --ext-root "$tmp/ext" --cap "$cap" 2>&1)"; RC=$?
  local code; code="$(printf '%s\n' "$OUT" | sed -n 's/^VERDICT: .* -- \([A-Z]*\) at pairs=.*/\1/p' | tail -n 1)"
  SIG="rc=$RC calls=$(wc -l <"$CALLS" | tr -d ' ') code=${code:--}"
}
# case <label> <name> <cap> <want sig> <tables...>: the subject must give exactly <want sig>
check() { local label="$1" want="$2"; shift 2; run_case "$T" "$@"; [[ "$SIG" == "$want" ]] && pass "$label" || fail "$label (got '$SIG', want '$want')" "$OUT"; }
# mutant <name> <file> <old> <new>: a copy of the tree with one exact replacement; M = its eval dir
mutant() {
  local M0="$tmp/m.$1/benchmarks/eval"; mkdir -p "$tmp/m.$1"; cp -R "$tmp/tree/benchmarks" "$tmp/m.$1/"; M="$M0"
  python3 -I -B - "$M0/$2" "$3" "$4" <<'PY' || { fail "mutation $1 did not apply" ""; return 1; }
import sys
p, a, b = sys.argv[1:4]; t = open(p).read()
assert t.count(a) == 1, "pattern count %d: %s" % (t.count(a), a)
open(p, "w").write(t.replace(a, b))
PY
  case "$2" in
    *.py) python3 -I -B -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[1] + ".pyc-check", doraise=True)' "$M0/$2" 2>/dev/null || { fail "mutation $1 does not parse (a syntax error is not a catch)" ""; return 1; } ;;
    *.sh) bash -n "$M0/$2" 2>/dev/null || { fail "mutation $1 does not parse (a syntax error is not a catch)" ""; return 1; } ;;
  esac
}
# red <label> <want sig> <mutant name> <case args...>: the mutant must NOT give the exact outcome the subject gives
red() { local label="$1" want="$2" m="$3"; shift 3; run_case "$M" "$@"; [[ "$SIG" != "$want" ]] && { pass "$label"; echo "MUTATION-RED $m ($SIG)"; } || fail "$label: the mutant gave the subject's outcome '$SIG'" "$OUT"; }

# ---- the cases --------------------------------------------------------------------------------------------------------------------------------------------
# 1. the sandbox probe fails -> refused before anything, nothing called
PROBE="$FALSE" check "refuses inside a sandbox (nested sandbox-exec fails): rc 2, no cell" "rc=2 calls=0 code=-" sb 62
[[ "$OUT" == *"OUTSIDE it"* && "$OUT" == *"nested sandbox-exec cannot start"* ]] && pass "  ... and tells the owner to run it outside" || fail "sandbox message" "$OUT"
# 2. a grader byte changed after the prereg was written -> refused, nothing called
echo '# edited after the prereg' >>"$T/corpus/prod-spec/t3/grade.sh"
check "refuses a digest mismatch: rc 2, no cell" "rc=2 calls=0 code=-" dg 62
[[ "$OUT" == *"grader digest mismatch"* && "$OUT" == *"no model call was made"* ]] && pass "  ... and names the digest mismatch" || fail "digest message" "$OUT"
sed -i.bak '$d' "$T/corpus/prod-spec/t3/grade.sh"; rm -f "$T/corpus/prod-spec/t3/grade.sh.bak"
# 3. the early stop: skill wins both pairs -> at look 2 (w=2 l=0 p=0.5 <= 0.51) SUPPORTED after 4 cells; order = prereg order, first arm alternates
check "early stop at look 2: SUPPORTED, exactly 4 cells paid" "rc=0 calls=4 code=EFFICACY" early 62
[[ "$(tr '\n' ',' <"$CALLS")" == "t1 skill,t1 ext-superpowers,t2 ext-superpowers,t2 skill," ]] && pass "  ... pairs in prereg order, first arm alternating" || fail "call order" "$(cat "$CALLS")"
[[ "$OUT" == *"VERDICT: SUPPORTED -- EFFICACY at pairs=2 w=2 l=0"* ]] && pass "  ... final verdict line" || fail "verdict line" "$OUT"
# 4. futility stop: two ties (both pass) -> look 2 w-l=0 <= 0 -> NOT SUPPORTED after 4 cells
check "futility stop at look 2: NOT SUPPORTED after 4 cells" "rc=0 calls=4 code=FUTILITY" fut 62 "t1 ext-superpowers 1 0.25" "t2 ext-superpowers 1 0.25"
# 5. the whole pool, no early stop: FINAL at the last look (the pool size, not the schedule's 100)
check "no stop: all 6 pairs run, FINAL at look 6, NOT SUPPORTED" "rc=0 calls=12 code=FINAL" full 62 "t2 ext-superpowers 1 0.25" "t4 ext-superpowers 1 0.25" "t5 ext-superpowers 1 0.25" "t6 ext-superpowers 1 0.25"
# 6. the spend cap: cap 0.6, USD 0.25 a cell -> a third cell would take spent 0.50 past 0.6
check "spend cap: stops before the cell that would pass USD 0.60 (2 cells), rc 10, NO DECISION" "rc=10 calls=2 code=CAP" cap 0.6
# 7. resume: cap 0.8 stops after 3 cells; the second run continues from the log (the stop needs 1 more cell) and never re-pays one
check "resume 1/2: cap 0.8 stops after 3 cells" "rc=10 calls=3 code=CAP" res1 0.8; C1="$(cat "$CALLS")"
KEEP=1 check "resume 2/2: the re-run continues from the log: 1 more cell, then the decision" "rc=0 calls=1 code=EFFICACY" res2 62
[[ "$(printf '%s\n%s\n' "$C1" "$(cat "$CALLS")" | sort | uniq -d | wc -l | tr -d ' ')" == 0 && "$(wc -l <"$T/results/prereg.jsonl" | tr -d ' ')" == 4 ]] && pass "  ... no cell paid twice, 4 rows in the log" || fail "re-paid a cell" "$C1 / $(cat "$CALLS")"
# 8. append-only: the stub damages the log's first line on the 2nd call
STUB_CLOBBER_AT=2 check "append-only: a changed first line aborts the run (rc 4) after the damaging cell" "rc=4 calls=2 code=-" app 62
[[ "$OUT" == *"not append-only"* ]] && pass "  ... and says so" || fail "append message" "$OUT"
# 9. a cell with no verdict is re-run once, then its pair is skipped (never a tie, never replaced); the run goes on
STUB_ERR_CELL="t1:skill" check "verdictless cell: re-run once (2 attempts), pair skipped, the run goes on" "rc=0 calls=6 code=EFFICACY" err 62
[[ "$(grep -c '^t1 ' "$CALLS")" == 2 && "$OUT" == *"skipped=1"* ]] && pass "  ... t1 paid exactly twice, 1 pair skipped in the verdict line" || fail "skip accounting" "$OUT"

# 9b. (p689) a duplicate grader label fails closed: the same task listed twice yields the same labels twice, and digests() must raise Refused naming the label (it used to
#     keep the last file silently); a file named test_keyed.py is listed under its REAL path (no alias), once
dup_sig() { python3 -I -B - "$1/lib" "$tmp/dupcorpus" "$2" <<'PY'
import sys
sys.path.insert(0, sys.argv[1]); import prereg
tasks = sys.argv[3].split(",")
try:
    d = prereg.digests(sys.argv[2], tasks)
except prereg.Refused as e:
    print("refused:" + str(e).split(" a label")[0]); sys.exit(0)
print("ok:%d" % len(d))
PY
}
mkdir -p "$tmp/dupcorpus"; cp -R "$T/corpus/prod-spec" "$tmp/dupcorpus/"; mkdir -p "$tmp/dupcorpus/prod-spec/t1/hidden"; echo x >"$tmp/dupcorpus/prod-spec/t1/hidden/test_keyed.py"   # a copy: the run tree stays as preregistered
got="$(dup_sig "$T" prod-spec/t1,prod-spec/t1)"
[[ "$got" == "refused:duplicate grader label corpus/prod-spec/t1/grade.sh:" ]] && pass "duplicate label: digests() refuses (exact message prefix)" || fail "duplicate label (got '$got')" "$got"
got="$(dup_sig "$T" prod-spec/t1)"
tpl="$(python3 -I -B "$T/lib/prereg.py" template "$tmp/dupcorpus" h arm 1 claude 2026-12-21 prod-spec/t1)"
[[ "$got" == ok:* ]] && grep -q '^  corpus/prod-spec/t1/hidden/test_keyed.py: [0-9a-f]\{64\}$' <<<"$tpl" \
  && pass "a single task is accepted and test_keyed.py is listed under its real path" || fail "single task / real path (got '$got')" "$got"

# ---- the mutations: the same case on a copy with ONE rule broken must not give the subject's exact outcome (small caps keep each mutant to a few cells) ----
echo "--- mutations"
PROBE="$TRUE"
mutant nosandbox run-prereg.sh '(( probe_rc == 0 )) ||' 'true ||' && PROBE="$FALSE" red "MUT:sandbox-probe-ignored is caught by case 1 (mutant goes on to the cap stop)" "rc=2 calls=0 code=-" nosandbox sb 0.1
PROBE="$TRUE"
echo '# edited after the prereg' >>"$T/corpus/prod-spec/t3/grade.sh"
mutant nodigest run-prereg.sh 'py "$here/lib/prereg.py" check' 'true' && red "MUT:digest-check-removed is caught by case 2" "rc=2 calls=0 code=-" nodigest dg 0.1
sed -i.bak '$d' "$T/corpus/prod-spec/t3/grade.sh"; rm -f "$T/corpus/prod-spec/t3/grade.sh.bak"
mutant noearly lib/prereg_run.py 'if v != "CONTINUE":' 'if False:' && red "MUT:early-stop-removed is caught by case 3 (mutant runs on to the cap)" "rc=0 calls=4 code=EFFICACY" noearly early 1.2
mutant nocap lib/prereg_run.py 'if spent + est > cap + 1e-9:' 'if False:' && red "MUT:cap-check-removed is caught by case 6" "rc=10 calls=2 code=CAP" nocap cap 0.6
mutant norepay lib/prereg_run.py '        if v:
            return "done"' '        if False:
            return "done"' && { KEEP=1; run_case "$M" mres1 0.8; C1="$(cat "$CALLS")"; run_case "$M" mres2 1.2; KEEP=
  [[ "$(printf '%s\n%s\n' "$C1" "$(cat "$CALLS")" | sort | uniq -d | wc -l | tr -d ' ')" != 0 ]] && { pass "MUT:done-cell-skip-removed is caught by case 7 (a cell is paid twice)"; echo "MUTATION-RED norepay ($SIG)"; } || fail "norepay mutant paid no cell twice" "$OUT"; }
mutant noappend run-prereg.sh 'prefix check "$out" "$snap_size" "$snap_sha")" ||' 'prefix snap "$out")" ||' && STUB_CLOBBER_AT=2 red "MUT:append-only-check-removed is caught by case 8 (mutant runs on to the cap)" "rc=4 calls=2 code=-" noappend app 0.6
mutant norot lib/prereg_run.py 'if i % 2 == 0 else (arm_b, arm_a)' 'if True else (arm_b, arm_a)' && { run_case "$M" rot 0.8; [[ "$(tr '\n' ',' <"$CALLS")" != "t1 skill,t1 ext-superpowers,t2 ext-superpowers," ]] && { pass "MUT:arm-rotation-removed is caught by case 3's order"; echo "MUTATION-RED norot ($(tr '\n' ',' <"$CALLS"))"; } || fail "norot mutant kept the order" "$(cat "$CALLS")"; }

mutant nodup lib/prereg.py '        if k in out:
            raise Refused("duplicate grader label %s: a label names exactly one file" % k)
' '' && { got="$(dup_sig "$M" prod-spec/t1,prod-spec/t1 2>&1)"; [[ "$got" == "ok:"* ]] && { pass "MUT:duplicate-label-check-removed is caught by case 9b (the mutant accepts a duplicate)"; echo "MUTATION-RED nodup ($got)"; } || fail "nodup mutant still refused: $got" "$got"; }

echo "run-prereg-selftest: $ok ok, $failed failed"
[[ $failed -eq 0 ]]
