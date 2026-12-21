#!/usr/bin/env bash
# time-budget-check-selftest.sh -- scripts/time-budget-check.py on scratch fixtures (never the real budget):
#   weights mode: under budget passes; a new weight above the suite default with no exception row FAILS naming it; an exception is
#   honoured and absorbs the tolerance; over exception * tolerance fails; a stale exception (suite gone, no such gate, or the suite
#   back under the default) is named; a gate exception is valid while the gate exists.
#   results mode: under ceiling passes; over by less than the tolerance passes; over by more fails naming the id; an exception is
#   honoured; --run keeps one run only; --advisory-suites turns a suite overrun into a WARN while a gate overrun still fails;
#   an empty result set is exit 2, never a pass.
#   A copy of the checker whose comparisons are removed (the mutation) passes the over-budget fixtures: the RED cases come from them.
# Ends with "N ok".
# provenance: candidate; ttl: 2027-06-30
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../time-budget-check.py"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
tab=$'\t'

printf 'g-one\ng-two\n' > "$tmp/gates"
budget() { # budget FILE [extra exception rows...]
  local f="$1"; shift
  { printf '# fixture\n*gate\t15\n*suite\t60\n'; local r; for r in "$@"; do printf '%s\n' "${r//|/$tab}"; done; } > "$f"
}
weights() { { printf '# w\n'; local r; for r in "$@"; do printf '%s\n' "${r//|/$tab}"; done; } > "$tmp/w.tsv"; }
line() { printf 'v3\t%s\tcmd\t0\t%s\tsha\tutc\t1\ttree\t%s\t\t\tenv\trunner\n' "$1" "$2" "${3:-run1}"; }
runw() { python3 -I -B "${1:-$script}" --budget "$tmp/b.tsv" --weights "$tmp/w.tsv" --gate-list "$tmp/gates" 2>&1; }
runr() { local s="$1"; shift; python3 -I -B "$s" --budget "$tmp/b.tsv" --results "$tmp/r.tsv" "$@" 2>&1; }
expect() { # expect NAME WANT_RC WANT_SUBSTR GOT_RC GOT_OUT
  [[ "$4" == "$2" && "$5" == *"$3"* ]] && pass || fail "$1: rc=$4 (want $2), output: $5"
}

# ---- weights mode
budget "$tmp/b.tsv" "slow-selftest.sh|70|reason"
weights "a-selftest.sh|60" "slow-selftest.sh|70"
out=$(runw); rc=$?; expect "weights: under budget and an exception at its number" 0 "0 failure(s)" "$rc" "$out"

weights "a-selftest.sh|60" "slow-selftest.sh|100"
out=$(runw); rc=$?; expect "weights: within exception x tolerance (100 <= 70*1.5=105) passes" 0 "0 failure(s)" "$rc" "$out"

weights "a-selftest.sh|60" "slow-selftest.sh|106"
out=$(runw); rc=$?; expect "weights: over exception x tolerance fails, names the suite" 1 "FAIL  slow-selftest.sh: weight 106 s exceeds its exception 70 s" "$rc" "$out"

weights "a-selftest.sh|61" "slow-selftest.sh|70"
out=$(runw); rc=$?; expect "weights: a NEW row above 60 with no exception fails, names it" 1 "FAIL  a-selftest.sh: weight 61 s is over the 60 s suite ceiling and has no exception row" "$rc" "$out"

weights "a-selftest.sh|60"
out=$(runw); rc=$?; expect "weights: a stale exception (suite gone) is named" 1 "FAIL  slow-selftest.sh: stale exception (no such suite" "$rc" "$out"

weights "a-selftest.sh|60" "slow-selftest.sh|40"
out=$(runw); rc=$?; expect "weights: an exception for a suite back under the default is named stale" 1 "FAIL  slow-selftest.sh: stale exception (weight 40 s is within" "$rc" "$out"

budget "$tmp/b.tsv" "g-one|40|reason" "g-gone|40|reason"
weights "a-selftest.sh|5"
out=$(runw); rc=$?; expect "weights: a gate exception for a real gate is fine, for a missing gate it is stale" 1 "FAIL  g-gone: stale exception" "$rc" "$out"
[[ "$out" != *"g-one"* ]] && pass || fail "weights: the real gate exception was named stale: $out"

# ---- results mode
budget "$tmp/b.tsv" "slow-selftest.sh|70|reason" "g-one|40|reason"
{ line g-two 15000; line selftest:a-selftest.sh 60000; line selftest:slow-selftest.sh 70000; line g-one 40000; } > "$tmp/r.tsv"
out=$(runr "$script"); rc=$?; expect "results: everything at its ceiling passes" 0 "0 failure(s)" "$rc" "$out"

{ line g-two 22000; } > "$tmp/r.tsv"
out=$(runr "$script"); rc=$?; expect "results: a gate over by less than the tolerance (22 <= 15*1.5=22.5) passes" 0 "0 failure(s)" "$rc" "$out"

{ line g-two 23000; line g-one 10000; } > "$tmp/r.tsv"
out=$(runr "$script"); rc=$?; expect "results: a gate over by more than the tolerance fails, names it" 1 "FAIL  g-two: measured 23.0 s exceeds the 15 s ceiling" "$rc" "$out"

{ line g-one 59000; } > "$tmp/r.tsv"
out=$(runr "$script"); rc=$?; expect "results: a gate exception is honoured (59 <= 40*1.5)" 0 "0 failure(s)" "$rc" "$out"

{ line selftest:a-selftest.sh 91000; } > "$tmp/r.tsv"
out=$(runr "$script"); rc=$?; expect "results: a suite over 60*1.5 fails, named with its path" 1 "FAIL  selftest:a-selftest.sh: measured 91.0 s" "$rc" "$out"

out=$(runr "$script" --advisory-suites); rc=$?; expect "results: --advisory-suites turns the suite overrun into a WARN" 0 "WARN  selftest:a-selftest.sh" "$rc" "$out"

{ line selftest:a-selftest.sh 91000; line g-two 40000; } > "$tmp/r.tsv"
out=$(runr "$script" --advisory-suites); rc=$?; expect "results: --advisory-suites still fails a gate overrun" 1 "FAIL  g-two" "$rc" "$out"

{ line g-two 90000 old; line g-two 1000 run1; } > "$tmp/r.tsv"
out=$(runr "$script" --run run1); rc=$?; expect "results: --run keeps only that run's lines" 0 "checked 1," "$rc" "$out"

out=$(runr "$script" --run nope); rc=$?; expect "results: no line for the run is exit 2, never a pass" 2 "nothing was checked" "$rc" "$out"

out=$(python3 -I -B "$script" --budget "$tmp/b.tsv" 2>&1); rc=$?; expect "usage: no mode given is exit 2" 2 "nothing to check" "$rc" "$out"

# ---- the mutation: the comparisons removed => the over-budget fixtures go green, so the RED cases above come from them
sed -e 's/if w\[name\] > limit:/if False:/' -e 's/elif w\[name\] > defaults\["\*suite"\]:/elif False:/' \
    -e 's/if worst\[ident\] > ceil \* tol:/if False:/' "$script" > "$tmp/mut.py"
cmp -s "$script" "$tmp/mut.py" && fail "mutation did not change the checker (stale anchor)"
weights "a-selftest.sh|61" "slow-selftest.sh|999"
out=$(runw "$tmp/mut.py"); rc=$?; expect "mutation: skipping the weight comparison passes an over-ceiling weight (so the real check is what failed it)" 0 "checked 2" "$rc" "$out"
[[ "$rc" -eq 0 && "$out" == *"checked 2"* ]] && echo "MUTATION-RED: skip-weight-comparison"
{ line selftest:a-selftest.sh 91000; line g-two 90000; } > "$tmp/r.tsv"
out=$(runr "$tmp/mut.py"); rc=$?; expect "mutation: skipping the results comparison passes an over-ceiling measurement" 0 "0 failure(s)" "$rc" "$out"
[[ "$rc" -eq 0 && "$out" == *"0 failure(s)"* ]] && echo "MUTATION-RED: skip-results-comparison"

printf '%d ok\n' "$ok"
[[ "$bad" -eq 0 ]] || { printf '%d FAILED\n' "$bad"; exit 1; }
