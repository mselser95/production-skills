#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# runner-dataset-selftest.sh -- scripts/runner-dataset.py on SYNTHETIC fixtures (no network, no gh): the schema of
# benchmarks/runner-shards.tsv, idempotence (a (run, shard) is never written twice), a missing runner.tsv skipped with a note and
# never invented, append-only, and two mutants of the script (idempotence dropped, a calibration value invented) that must go RED.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RD="${RUNNER_DATASET:-$here/../runner-dataset.py}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
eq() { [[ "$1" == "$2" ]]; check "$3" $?; }
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }

# fixture: run 100 (shards 0 and 1 have runner.tsv), run 90 (older: results and jobs, no runner.tsv)
mk() { # <dir>
  local D="$1"; mkdir -p "$D/100" "$D/90"
  printf '{"n":"selftests (shard 0)","s":"2026-12-15T10:00:00Z","c":"2026-12-15T10:01:30Z"}\n{"n":"selftests (shard 1)","s":"2026-12-15T10:00:00Z","c":"2026-12-15T10:02:00Z"}\n' > "$D/100/jobs.jsonl"
  cp "$D/100/jobs.jsonl" "$D/90/jobs.jsonl"
  printf '{"conclusion":"success","evidence_shards":2}\n' > "$D/100/meta.json"; printf '{"conclusion":"failure","evidence_shards":16}\n' > "$D/90/meta.json"
  line() { printf 'v3\tselftest:%s\tbash x\t%s\t%s\tabc\tu\t1\tt\tr\t1\te\tv\tr\n' "$1" "$2" "$3"; }
  { line a.sh 0 40000; line b.sh 0 20500; line c.sh 1 99000; } > "$D/100/results-0.tsv"   # c.sh failed: not a suite wall
  { line d.sh 0 70000; } > "$D/100/results-1.tsv"
  cp "$D/100/results-0.tsv" "$D/90/results-0.tsv"
  printf 'v1\t0\t100\t1\tIntel(R) Xeon(R) Platinum 8272CL\t4\t20260101\tubuntu24\t1024\t3300\n' > "$D/100/runner-0.tsv"
  printf 'v1\t1\t100\t1\tAMD EPYC 7763 64-Core Processor\t4\t20260101\tubuntu24\t1024\t2100\n' > "$D/100/runner-1.tsv"
}
mk "$T/in"
OUT="$T/out/runner-shards.tsv"
has() { grep -qxF -- "$1" "$OUT"; }

python3 -I -B "$RD" collect "$T/in" --out "$OUT" >"$T/o1" 2>"$T/e1"; check "first collect exits 0" $?
h="$(head -1 "$OUT")"; eq "$h" $'run_id\tshard\tcpu_model\tcalib_ms\tjob_wall_s\tsuite_wall_sum_s\tsuite_wall_max_s\tconclusion\tevidence_shards' "schema: the header names the nine columns"
nl="$(wc -l < "$OUT" | tr -d ' ')"; eq "$nl" 3 "one header and two rows (the run without runner.tsv adds none)"
awk -F'\t' 'NR>1 && NF!=9 {bad=1} END {exit bad}' "$OUT"; check "schema: every row has nine columns" $?
has $'100\t0\tIntel(R) Xeon(R) Platinum 8272CL\t3300\t90\t60.5\t40.0\tsuccess\t2'; check "row (100, 0): calib 3300, wall 90 s, suite sum 60.5 (the failed suite excluded), max 40.0" $?
has $'100\t1\tAMD EPYC 7763 64-Core Processor\t2100\t120\t70.0\t70.0\tsuccess\t2'; check "row (100, 1) carries its own runner and wall" $?
grep -q 'run 90 shard 0: no usable runner.tsv, skipped' "$T/e1"; check "a missing runner.tsv is skipped WITH a note" $?
! grep -q '^90\b' "$OUT"; check "no row is invented for the run without runner.tsv" $?

cp "$OUT" "$T/before"
python3 -I -B "$RD" collect "$T/in" --out "$OUT" >"$T/o2" 2>/dev/null; check "second collect exits 0" $?
cmp -s "$OUT" "$T/before"; check "idempotence: collecting the same input again leaves the file byte-identical" $?
grep -q '0 new row' "$T/o2"; check "idempotence: the second run reports 0 new rows" $?

# append-only: a new run adds rows after the existing ones, the old lines are untouched
mkdir -p "$T/in/110"; cp "$T/in/100/jobs.jsonl" "$T/in/100/results-0.tsv" "$T/in/110/"; printf '{"conclusion":"cancelled","evidence_shards":16}\n' > "$T/in/110/meta.json"; printf 'v1\t0\t110\t1\tIntel(R) Xeon(R) Platinum 8272CL\t4\t20260101\tubuntu24\t1024\t3000\n' > "$T/in/110/runner-0.tsv"
python3 -I -B "$RD" collect "$T/in" --out "$OUT" >/dev/null 2>&1
[[ "$(head -3 "$OUT")" == "$(cat "$T/before")" && "$(wc -l < "$OUT" | tr -d ' ')" == 4 ]]; check "append-only: the old lines stay first, the new run's row is added" $?

has $'110\t0\tIntel(R) Xeon(R) Platinum 8272CL\t3000\t90\t60.5\t40.0\tcancelled\t16'; check "a cancelled run whose shard finished is recorded with its conclusion and its EVIDENCE_SHARDS regime" $?
mkdir -p "$T/in/120"; cp "$T/in/100/jobs.jsonl" "$T/in/100/results-0.tsv" "$T/in/100/runner-0.tsv" "$T/in/120/"
python3 -I -B "$RD" collect "$T/in" --out "$OUT" >/dev/null 2>"$T/e3"; ! grep -q '^120\b' "$OUT"; check "a run without meta.json adds no row (conclusion and regime are never guessed)" $?
grep -q 'run 120: no usable meta.json' "$T/e3"; check "a run without meta.json is skipped WITH a note" $?

# a hand-damaged dataset is refused, not repaired
printf 'bogus\n' > "$T/bad.tsv"; python3 -I -B "$RD" collect "$T/in" --out "$T/bad.tsv" >/dev/null 2>&1; [[ $? == 1 ]]; check "a file with a foreign header is refused (rc 1)" $?

# MUTANTS: each must make the same checks fail (RED)
[[ "${RUNNER_DATASET_INNER:-}" == 1 ]] && { echo "runner-dataset-selftest: $n cases, $fail failed"; exit $((fail > 0)); }
python3 -I -B -c "
import sys
s=open(sys.argv[1]).read()
a=s.replace('if (run, sh) in keys:  # IDEMPOTENCE', 'if False:  # IDEMPOTENCE')
b=s.replace('rn = read_runner(os.path.join(d, \"runner-%s.tsv\" % sh))', 'rn = read_runner(os.path.join(d, \"runner-%s.tsv\" % sh)) or (\"unknown\", 1000)')
assert a!=s and b!=s
open(sys.argv[2],'w').write(a); open(sys.argv[3],'w').write(b)" "$RD" "$T/m-nodup.py" "$T/m-invent.py"; check "both mutants were applied to the script" $?
_mf=$fail
RUNNER_DATASET="$T/m-nodup.py" RUNNER_DATASET_INNER=1 bash "${BASH_SOURCE[0]}" >/dev/null 2>&1; [[ $? != 0 ]]; check "MUTANT idempotence dropped -> duplicate rows -> RED" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: idempotence-dropped"
_mf=$fail
RUNNER_DATASET="$T/m-invent.py" RUNNER_DATASET_INNER=1 bash "${BASH_SOURCE[0]}" >/dev/null 2>&1; [[ $? != 0 ]]; check "MUTANT invented calib value for a missing runner.tsv -> RED" $?
[[ $fail == "$_mf" ]] && echo "MUTATION-RED: invented-calib-value"

echo "runner-dataset-selftest: $n cases, $fail failed"
exit $((fail > 0))
