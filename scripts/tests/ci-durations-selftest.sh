#!/usr/bin/env bash
# ci-durations-selftest.sh -- scripts/ci-durations.py on a scratch root and a JSON fixture (no network, never the real budget):
#   a row far from the CI median is STALE; a row near it is ok; a row inside the ratio but under --min-diff seconds is ok;
#   a name no run measured is MISSING; the median (not the mean) is used across runs; exit 1 on any STALE/MISSING, 0 when clean;
#   a budget exception row is compared too; an empty fixture is exit 2, never a pass.
#   A copy of the script whose staleness comparison is removed (the mutation) reports the stale row ok: the RED case.
# Ends with "N ok".
# provenance: candidate; ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../ci-durations.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
expect() { # expect NAME WANT_RC WANT_SUBSTR GOT_RC GOT_OUT
  [[ "$4" == "$2" && "$5" == *"$3"* ]] && pass || fail "$1: rc=$4 (want $2), output: $5"
}
mkdir -p "$tmp/root/benchmarks"
printf '# w\nstale-selftest.sh\t100\naccurate-selftest.sh\t40\nsmall-selftest.sh\t4\ngone-selftest.sh\t30\nmedian-selftest.sh\t20\n' > "$tmp/root/benchmarks/selftest-weights.tsv"
printf '# b\n*gate\t15\n*suite\t60\nstale-selftest.sh\t100\treason\nslow-gate\t50\tgate row\n' > "$tmp/root/benchmarks/time-budget.tsv"
# three runs: stale = 20 s (row 100), accurate ~40 s, small 1 s (row 4, under min-diff), median 20/21/90 -> 21 (mean would be 43)
cat > "$tmp/fx.json" <<'JSON'
{"runs":[
 {"id":"1","durations":{"selftest:stale-selftest.sh":20,"selftest:accurate-selftest.sh":38,"selftest:small-selftest.sh":1,"selftest:median-selftest.sh":20,"slow-gate":12}},
 {"id":"2","durations":{"selftest:stale-selftest.sh":21,"selftest:accurate-selftest.sh":41,"selftest:small-selftest.sh":1,"selftest:median-selftest.sh":21,"slow-gate":14}},
 {"id":"3","durations":{"selftest:stale-selftest.sh":19,"selftest:accurate-selftest.sh":40,"selftest:small-selftest.sh":2,"selftest:median-selftest.sh":90,"slow-gate":13}}]}
JSON
run() { python3 -I -B "${1:-$script}" --root "$tmp/root" --fixture "$tmp/fx.json" 2>&1; }

out=$(run); rc=$?
expect "a stale row is flagged" 1 $'STALE\tstale-selftest.sh' "$rc" "$out"
expect "an accurate row is ok" 1 $'ok\taccurate-selftest.sh' "$rc" "$out"
expect "a small row under --min-diff is ok" 1 $'ok\tsmall-selftest.sh' "$rc" "$out"
expect "a suite no run measured is MISSING" 1 $'MISSING\tgone-selftest.sh' "$rc" "$out"
expect "the median across runs is used (21, not the 43 mean)" 1 $'ok\tmedian-selftest.sh\t21.0' "$rc" "$out"
expect "a budget-only gate row is compared (13 s vs 50 s)" 1 $'STALE\tslow-gate\t13.0' "$rc" "$out"
expect "the summary counts problems" 1 "3 STALE/MISSING" "$rc" "$out"

# clean tree: only accurate rows -> exit 0
printf '# w\naccurate-selftest.sh\t40\n' > "$tmp/root/benchmarks/selftest-weights.tsv"
printf '# b\n*gate\t15\n*suite\t60\n' > "$tmp/root/benchmarks/time-budget.tsv"
out=$(run); rc=$?; expect "an all-accurate table exits 0" 0 "0 STALE/MISSING" "$rc" "$out"

# empty fixture -> exit 2
printf '{"runs":[]}' > "$tmp/empty.json"
out=$(python3 -I -B "$script" --root "$tmp/root" --fixture "$tmp/empty.json" 2>&1); rc=$?
expect "an empty fixture is exit 2, not a pass" 2 "nothing was checked" "$rc" "$out"

# mutation: the staleness comparison removed -> a stale row passes (so the real comparison is what flags it)
printf '# w\nstale-selftest.sh\t100\n' > "$tmp/root/benchmarks/selftest-weights.tsv"
sed 's/stale = any(row is not None and abs(row - m) > min_diff and (row > m \* ratio or row \* ratio < m)/stale = any(False/' "$script" > "$tmp/mut.py"
cmp -s "$script" "$tmp/mut.py" && fail "mutation did not change the script (stale anchor)"
out=$(run); rc=$?; expect "real script flags the stale row" 1 "STALE" "$rc" "$out"
out=$(run "$tmp/mut.py"); rc=$?; expect "mutation: no comparison reports the stale row ok" 0 "0 STALE/MISSING" "$rc" "$out"
[[ "$rc" == 0 && "$out" == *"0 STALE/MISSING"* ]] && echo "MUTATION-RED: stale-comparison-removed"

# --write: stale row updated, accurate row kept, a suite no run measured kept, comments kept, over-60 suite gets a debt row
mkdir -p "$tmp/w/benchmarks"
printf '# wcomment\nstale-selftest.sh\t100\naccurate-selftest.sh\t40\ngone-selftest.sh\t30\nbig-selftest.sh\t70\n' > "$tmp/w/benchmarks/selftest-weights.tsv"
printf '# bcomment\n*gate\t15\n*suite\t60\nstale-selftest.sh\t100\treason\ngone-selftest.sh\t90\tkept\n' > "$tmp/w/benchmarks/time-budget.tsv"
cat > "$tmp/wfx.json" <<'JSON'
{"runs":[
 {"id":"1","durations":{"selftest:stale-selftest.sh":20,"selftest:accurate-selftest.sh":38,"selftest:big-selftest.sh":99}},
 {"id":"2","durations":{"selftest:stale-selftest.sh":21,"selftest:accurate-selftest.sh":41,"selftest:big-selftest.sh":100.2}},
 {"id":"3","durations":{"selftest:stale-selftest.sh":19,"selftest:accurate-selftest.sh":40,"selftest:big-selftest.sh":101}}]}
JSON
out=$(python3 -I -B "$script" --root "$tmp/w" --fixture "$tmp/wfx.json" --write 2>&1); rc=$?
wt=$(cat "$tmp/w/benchmarks/selftest-weights.tsv"); bt=$(cat "$tmp/w/benchmarks/time-budget.tsv")
expect "--write exits 0 and counts rows" 0 "changed 3 row(s), 1 added" "$rc" "$out"
expect "--write updates a stale weight row to the median" 0 $'stale-selftest.sh\t20' 0 "$wt"
expect "--write leaves an accurate row alone" 0 $'accurate-selftest.sh\t40' 0 "$wt"
expect "--write never drops a suite without CI data" 0 $'gone-selftest.sh\t30' 0 "$wt"
expect "--write keeps comments" 0 "# wcomment" 0 "$wt"
expect "--write deletes an exception whose median is under 60 s" 0 "# bcomment" 0 "$bt"
[[ "$bt" != *"stale-selftest.sh"* ]] && pass || fail "--write kept a budget row for a suite under 60 s"
expect "--write keeps a budget row with no CI data" 0 $'gone-selftest.sh\t90' 0 "$bt"
expect "--write adds a debt row for a suite over 60 s" 0 $'big-selftest.sh\t101\tover R37 budget: debt' 0 "$bt"

# --artifacts: the artifacts' own shape (DIR/<run>/<shard>/results.tsv, v3 lines): median over runs, a suite no artifact has is
# MISSING, and a FAILED line (exit != 0) is not a measurement. Mutation: failed lines counted -> the failed lines win the median.
art="$tmp/art"; mkdir -p "$art/r1/shard-0" "$art/r2/shard-0" "$art/r3/shard-0" "$art/r3/shard-1" "$tmp/aroot/benchmarks"
line() { printf 'v3\tselftest:%s\tbash x\t%s\t%s\tsha\tutc\t1\ttree\trun\t1 ok\tev\tenv\trunner\n' "$1" "$2" "$3"; }
{ line med-selftest.sh 0 10000; line kot-selftest.sh 0 50000; } > "$art/r1/shard-0/results.tsv"
{ line med-selftest.sh 0 12000; line kot-selftest.sh 1 400000; } > "$art/r2/shard-0/results.tsv"
{ line med-selftest.sh 0 90000; line kot-selftest.sh 1 500000; } > "$art/r3/shard-0/results.tsv"
line kot-selftest.sh 0 54000 > "$art/r3/shard-1/results.tsv"
printf '# w\nmed-selftest.sh\t12\nkot-selftest.sh\t52\nabsent-selftest.sh\t9\n' > "$tmp/aroot/benchmarks/selftest-weights.tsv"
printf '# b\n*gate\t15\n*suite\t60\n' > "$tmp/aroot/benchmarks/time-budget.tsv"
arun() { python3 -I -B "${1:-$script}" --root "$tmp/aroot" --artifacts "$art" 2>&1; }
out=$(arun); rc=$?
expect "artifacts: the median across runs (12, not the 37.3 mean)" 1 $'ok\tmed-selftest.sh\t12.0' "$rc" "$out"
expect "artifacts: a failed line is excluded (kot: 50 and 54 pass, 400 and 500 failed -> 52)" 1 $'ok\tkot-selftest.sh\t52.0' "$rc" "$out"
expect "artifacts: a suite in no artifact is MISSING" 1 $'MISSING\tabsent-selftest.sh' "$rc" "$out"
sed 's/ and f\[3\] == "0"//' "$script" > "$tmp/mut2.py"
cmp -s "$script" "$tmp/mut2.py" && fail "failed-line mutation did not change the script (stale anchor)"
out=$(arun "$tmp/mut2.py"); rc=$?
[[ "$out" == *$'ok\tkot-selftest.sh\t52.0'* ]] && fail "mutation: failed line included but the median is still 52" || pass
expect "mutation: a failed 500 s line is counted (kot becomes STALE at 54)" 1 $'STALE\tkot-selftest.sh' "$rc" "$out"
[[ "$rc" == 1 && "$out" == *$'STALE\tkot-selftest.sh'* ]] && echo "MUTATION-RED: failed-line-filter-removed"

printf '%d ok\n' "$ok"
[[ "$bad" -eq 0 ]] || { printf '%d FAILED\n' "$bad"; exit 1; }
