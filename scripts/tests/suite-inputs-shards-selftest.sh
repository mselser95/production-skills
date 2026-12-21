#!/usr/bin/env bash
# suite-inputs-shards-selftest.sh -- the suite-inputs shard plan (benchmarks/suite-inputs-shards.tsv) covers every traced suite EXACTLY once, and
# scripts/suite-inputs-ci.sh follows it: the union of `--shard I/N` over the matrix is every traced suite, each in one shard; a plan with a row dropped,
# duplicated, stale, or on a shard outside the run is red (a dropped row is a suite nobody traces).
# Usage: suite-inputs-shards-selftest.sh [--mutations]   (--mutations: each broken plan below must turn the check RED)
# provenance: candidate; ttl: 2027-06-30; pinning: false
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
plan=$here/benchmarks/suite-inputs-shards.tsv
ci=$here/scripts/suite-inputs-ci.sh
N=8
tmp=$(mktemp -d "${TMPDIR:-/tmp}/suite-shards.XXXXXX") || exit 2
trap 'rm -rf -- "$tmp"' EXIT
ok=0 bad=0
check() { if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok   $1"; else bad=$((bad + 1)); echo "FAIL $1 -- want [$2] got [$3]"; fi; }

# coverage <plan>: prints "covered" when the shards' union is every traced suite once and the plan has no stale row, else the reason
coverage() {
  local p=$1 i out rc all u plansuites
  all=$(SUITE_INPUTS_SHARDS=$p bash "$ci" --all --list 2>/dev/null | LC_ALL=C sort)
  [ -n "$all" ] || { echo "no traced suite"; return; }
  u=""
  for ((i = 0; i < N; i++)); do
    out=$(SUITE_INPUTS_SHARDS=$p bash "$ci" --all --list --shard "$i/$N" 2>&1); rc=$?
    [ "$rc" -eq 0 ] || { echo "shard $i/$N exit $rc: $out"; return; }
    case $out in *"nothing to trace"*) out= ;; esac
    u+=$out$'\n'
  done
  u=$(printf '%s' "$u" | grep -v '^$' | LC_ALL=C sort)
  [ "$u" = "$all" ] || { echo "union differs from the traced set"; return; }
  [ -z "$(printf '%s\n' "$u" | uniq -d)" ] || { echo "a suite is on two shards"; return; }
  plansuites=$(grep -v '^#' "$p" | grep -v '^$' | cut -f1 | LC_ALL=C sort)
  [ "$plansuites" = "$all" ] || { echo "plan rows differ from the traced set (stale or duplicate row)"; return; }
  echo covered
}

# default run: prove ONE mutation (the cheapest killer: a placeholder cost); MUT_INNER runs only that case and stops the inner run recursing
if [ -z "${MUT_INNER:-}" ] && [ "${1:-}" != --mutations ]; then MUT_INNER=1 bash "${BASH_SOURCE[0]}" --mutations || { echo "FAIL: default-run mutation placeholder-cost not caught"; exit 1; }; fi
if [ -n "${MUT_INNER:-}" ]; then
  costs_in() { python3 -I "$here/scripts/suite-inputs-plan.py" check "$1" "$here/benchmarks/suite-inputs-samples.tsv" >"$tmp/costs.in" 2>&1 && echo honest || echo refused; }
  [ "$(costs_in "$plan")" = honest ] || { echo "FAIL: control: the committed plan is not honest"; exit 1; }
  awk -F'\t' -v OFS='\t' '/^#/ || done {print; next} {$3 = "5.0"; done = 1; print}' "$plan" > "$tmp/fake.tsv"
  [ "$(costs_in "$tmp/fake.tsv")" = honest ] && { echo "FAIL: placeholder-cost mutant not caught"; exit 1; }
  # p692 positive requirement: the plan checker must refuse for its own reason ("plan says ..."), not crash
  grep -q 'plan says' "$tmp/costs.in" && ! grep -q Traceback "$tmp/costs.in" || { echo "FAIL: placeholder-cost mutant refused for a reason other than the cost check: $(head -c 120 "$tmp/costs.in")"; exit 1; }
  echo "MUTATION-RED: placeholder-cost"; exit 0
fi
check "the committed plan covers every traced suite exactly once" covered "$(coverage "$plan")"
sec=$(grep -v '^#' "$plan" | awk -F'\t' '{s[$2]+=$3} END {m=0; for (i in s) if (s[i]>m) m=s[i]; print (m <= 82 ? "balanced" : "max shard " m "s")}')
check "no shard's measured seconds exceed 82 (the job adds 5-19 s and p90 runs ~1.2x nominal; every job p90 < 110 s)" balanced "$sec"
samples=$here/benchmarks/suite-inputs-samples.tsv
costs() { python3 -I "$here/scripts/suite-inputs-plan.py" check "$1" "$samples" >"$tmp/costs.out" 2>&1 && echo honest || { echo "refused: $(head -n 1 "$tmp/costs.out")"; }; }
check "every plan cost is within 2x of its measured samples (no placeholder row)" honest "$(costs "$plan")"
# p692: a mutant plan is caught only when the checker refuses it for ITS OWN reason; a crash (a traceback, a failing shard) is a suite FAIL.
# On a failed guard the mutant's MUTATION-RED is suppressed: o is pushed past the pass counter the next check will reach.
guard_cov() { # <plan> <needle the plan check/ci prints for this mutant>
  local r; r=$(coverage "$1")
  case $r in *Traceback*) ;; *"$2"*) return 0 ;; esac
  bad=$((bad + 1)); echo "FAIL p692 mutant plan refused for another reason than [$2]: $(printf '%s' "$r" | head -c 160)"; o=$((ok + 10))
}
guard_costs() { # <plan> <needle>
  local r; r=$(costs "$1")
  case $r in *Traceback*) ;; *"$2"*) return 0 ;; esac
  bad=$((bad + 1)); echo "FAIL p692 mutant plan refused for another reason than [$2]: $(printf '%s' "$r" | head -c 160)"; o=$((ok + 10))
}
if [ "${1:-}" = --mutations ]; then
  first=$(grep -v '^#' "$plan" | head -1)
  grep -vF -- "$first" "$plan" > "$tmp/drop.tsv"
  o=$ok
  guard_cov "$tmp/drop.tsv" "is traced but has no row"
  check "MUTANT drop a row: red" "no" "$([ "$(coverage "$tmp/drop.tsv")" = covered ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: drop-row"; fi
  awk -F'\t' -v OFS='\t' '/^#/ || done {print; next} {$3 = "5.0"; done = 1; print}' "$plan" > "$tmp/fake.tsv"
  o=$ok
  guard_costs "$tmp/fake.tsv" "plan says"
  check "MUTANT a placeholder cost (5.0 for a measured row): red" "no" "$([ "$(costs "$tmp/fake.tsv")" = honest ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: placeholder-cost"; fi
  awk -F'\t' -v OFS='\t' '/^#/ || done {print; next} {$3 = $3 * 3; done = 1; print}' "$plan" > "$tmp/x3.tsv"
  o=$ok
  guard_costs "$tmp/x3.tsv" "plan says"
  check "MUTANT a cost 3x its samples: red" "no" "$([ "$(costs "$tmp/x3.tsv")" = honest ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: cost-3x"; fi
  { cat "$plan"; echo "$first"; } > "$tmp/dup.tsv"
  o=$ok
  guard_cov "$tmp/dup.tsv" "appears twice"
  check "MUTANT duplicate a row: red" "no" "$([ "$(coverage "$tmp/dup.tsv")" = covered ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: duplicate-row"; fi
  { cat "$plan"; printf 'scripts/tests/gone-selftest.sh\t0\t1\n'; } > "$tmp/stale.tsv"
  o=$ok
  guard_cov "$tmp/stale.tsv" "plan rows differ"
  check "MUTANT a stale row: red" "no" "$([ "$(coverage "$tmp/stale.tsv")" = covered ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: stale-row"; fi
  awk -F'\t' -v OFS='\t' -v n="$N" '/^#/ || done {print; next} {$2 = n; done = 1; print}' "$plan" > "$tmp/out.tsv"
  o=$ok
  guard_cov "$tmp/out.tsv" "but the run has"
  check "MUTANT a row on a shard outside the run: red" "no" "$([ "$(coverage "$tmp/out.tsv")" = covered ] && echo yes || echo no)"
  if [ "$ok" -gt "$o" ]; then echo "MUTATION-RED: row-outside-shard"; fi
fi
echo "$ok ok, $bad failed"
[ "$bad" -eq 0 ] && [ "$ok" -gt 0 ]
