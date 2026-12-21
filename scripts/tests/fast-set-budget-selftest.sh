#!/usr/bin/env bash
# fast-set-budget-selftest.sh -- scripts/time-budget-check.py --fast-set (R46: the WHOLE fast set under its budget, from committed weights).
#   under budget -> pass; over budget -> FAIL naming the 5 biggest contributors; a missing or stale weight row is named;
#   a ratchet holds an over-budget set (equal passes, above fails), a stale ratchet (at or under the budget) fails;
#   --record writes the ratchet when over budget and REFUSES to raise it or to record a set within budget.
#   Mutations (one per check, each must go RED on its fixture): the sum comparison removed, the ratchet comparison removed,
#   the record-rise refusal removed. Ends with "N ok".
# provenance: derived; invariant: R46 (docs/RULES.md); ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../time-budget-check.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fsb.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
expect() { # expect NAME WANT_RC WANT_SUBSTR GOT_RC GOT_OUT
  [[ "$4" == "$2" && "$5" == *"$3"* ]] && pass || fail "$1: rc=$4 (want $2), output: $5"
}
printf '# fixture\n*gate\t15\n*suite\t60\n*fast\t60\n' > "$tmp/b.tsv"
printf 'g1\ng2\ng3\ng4\ng5\ng6\ng7\n' > "$tmp/gates"
wts() { { printf '# w\n'; local r; for r in "$@"; do printf '%s\t%s\n' "${r%%=*}" "${r#*=}"; done; } > "$tmp/w.tsv"; }
run() { local s="${1:-$script}"; shift; python3 -I -B "$s" --budget "$tmp/b.tsv" --fast-set "$tmp/w.tsv" --fast-gates "$tmp/gates" --fast-ratchet "$tmp/r.tsv" "$@" 2>&1; }
rm -f "$tmp/r.tsv"

# ---- under budget
wts g1=10 g2=10.5 g3=10 g4=10 g5=9 g6=5 g7=5.5
out=$(run); rc=$?; expect "under budget (exactly 60.0) passes" 0 "sum 60.0 s (budget 60 s), 0 failure(s)" "$rc" "$out"
wts g1=1 g2=1 g3=1 g4=1 g5=1 g6=1 g7=1
out=$(run); rc=$?; expect "far under budget passes" 0 "sum 7.0 s" "$rc" "$out"

# ---- over budget: fail, name the top contributors
wts g1=30 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
out=$(run); rc=$?; expect "over budget fails" 1 "FAIL  fast-set sum 75.5 s is over the 60 s whole-set budget" "$rc" "$out"
[[ "$out" == *"g1 30.0 s; g2 20.0 s; g3 9.0 s; g4 8.0 s; g5 7.0 s"* && "$out" != *"g6 1.0"* ]] && pass || fail "over budget names exactly the 5 biggest, biggest first: $out"

# ---- completeness
wts g1=1 g2=1 g3=1 g4=1 g5=1 g6=1
out=$(run); rc=$?; expect "a gate with no weight row fails, named" 1 "FAIL  g7: no row in w.tsv" "$rc" "$out"
wts g1=1 g2=1 g3=1 g4=1 g5=1 g6=1 g7=1 gone=1
out=$(run); rc=$?; expect "a weight row for a gone gate is stale, named" 1 "FAIL  gone: stale weight row" "$rc" "$out"

# ---- ratchet
wts g1=30 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
printf '75.5\ttoday\n' > "$tmp/r.tsv"
out=$(run); rc=$?; expect "over budget but at its ratchet passes" 0 "ratchet 75.5 s), 0 failure(s)" "$rc" "$out"
printf '70.0\ttoday\n' > "$tmp/r.tsv"
out=$(run); rc=$?; expect "a sum RISING above its ratchet fails" 1 "rose above its ratchet 70.0 s" "$rc" "$out"
[[ "$out" == *"biggest: g1 30.0 s"* ]] && pass || fail "rise names the contributors: $out"
wts g1=1 g2=1 g3=1 g4=1 g5=1 g6=1 g7=1
printf '70.0\ttoday\n' > "$tmp/r.tsv"
out=$(run); rc=$?; expect "a ratchet while the set is back within budget is stale" 1 "stale: the sum 7.0 s is within the 60 s budget (delete the row)" "$rc" "$out"

# ---- --record
rm -f "$tmp/r.tsv"
wts g1=30 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
out=$(run "$script" --record --reason "baseline"); rc=$?; expect "record writes a ratchet at today's sum" 0 "RECORDED fast-set ratchet 75.5 s" "$rc" "$out"
[[ "$(grep -v '^#' "$tmp/r.tsv")" == $'75.5\tbaseline' ]] && pass || fail "record file content: $(cat "$tmp/r.tsv")"
wts g1=40 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
out=$(run "$script" --record --reason "again"); rc=$?; expect "record REFUSES to raise the ratchet (75.5 -> 85.5)" 1 "ratchet would RISE from 75.5 s to 85.5 s" "$rc" "$out"
[[ "$(grep -v '^#' "$tmp/r.tsv")" == $'75.5\tbaseline' ]] && pass || fail "a refused record left the file changed"
wts g1=20 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
out=$(run "$script" --record --reason "lower"); rc=$?; expect "record lowers the ratchet (65.5)" 0 "RECORDED fast-set ratchet 65.5 s" "$rc" "$out"
wts g1=1 g2=1 g3=1 g4=1 g5=1 g6=1 g7=1
rm -f "$tmp/r.tsv"
out=$(run "$script" --record --reason "x"); rc=$?; expect "record within budget is refused" 1 "nothing to ratchet" "$rc" "$out"
out=$(run "$script" --record); rc=$?; expect "record without --reason is exit 2" 2 "--record needs --reason" "$rc" "$out"

# ---- the mutations: each comparison removed, the matching fixture goes green (so the RED cases above come from the check)
wts g1=30 g2=20 g3=9 g4=8 g5=7 g6=1 g7=0.5
rm -f "$tmp/r.tsv"
sed -e 's/elif total > limit:/elif False:/' "$script" > "$tmp/m1.py"
cmp -s "$script" "$tmp/m1.py" && fail "mutation 1 did not change the checker (stale anchor)"
out=$(run "$tmp/m1.py"); rc=$?; expect "mutation 1: the sum comparison removed passes an over-budget set" 0 "0 failure(s)" "$rc" "$out"
printf '70.0\ttoday\n' > "$tmp/r.tsv"
sed -e 's/        if total > ratchet:/        if False:/' "$script" > "$tmp/m2.py"
cmp -s "$script" "$tmp/m2.py" && fail "mutation 2 did not change the checker (stale anchor)"
out=$(run "$tmp/m2.py"); rc=$?; expect "mutation 2: the ratchet comparison removed passes a rising sum" 0 "0 failure(s)" "$rc" "$out"
printf '70.0\ttoday\n' > "$tmp/r.tsv"
sed -e 's/elif ratchet is not None and total > ratchet:/elif False:/' "$script" > "$tmp/m3.py"
cmp -s "$script" "$tmp/m3.py" && fail "mutation 3 did not change the checker (stale anchor)"
out=$(run "$tmp/m3.py" --record --reason "m"); rc=$?; expect "mutation 3: the record-rise refusal removed lets the ratchet go up" 0 "RECORDED fast-set ratchet 75.5 s" "$rc" "$out"

printf '%d ok\n' "$ok"
[[ "$bad" -eq 0 ]] || { printf '%d FAILED\n' "$bad"; exit 1; }
