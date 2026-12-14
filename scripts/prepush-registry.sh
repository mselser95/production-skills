#!/usr/bin/env bash
# prepush-registry.sh -- registry completeness for every selftest the evidence runner resolves (a prepush-guard.sh check; runs alone too).
# A NEW or RENAMED selftest needs a row in benchmarks/selftest-weights.tsv (the shard plan refuses without it: every selftests shard dies in
# evidence-record), in benchmarks/suite-inputs.tsv (a suite with no row refuses to run cached) and in benchmarks/mutation-baseline.md, whose
# **total** row must equal the sum of its rows; then `scripts/counts.py --check`. Static: no suite is run. Exit 0 complete, 1 a row missing, 2 cannot run.
# Scope, measured on master 2026-12-12: every resolved suite has a weights row; the BASELINE covers only the three globs of mutation-baseline.sh
# (the module and template suites have none, by design); 11 older suites have no suite-inputs row and CI is green, so a missing suite-inputs row is
# a finding only for a suite the push ADDS: those are the arguments (`prepush-registry.sh <added selftest path>...`).
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2
W=benchmarks/selftest-weights.tsv; I=benchmarks/suite-inputs.tsv; M=benchmarks/mutation-baseline.md
for f in "$W" "$I" "$M" scripts/evidence-record.sh scripts/counts.py; do [[ -r "$f" ]] || { echo "prepush-registry: cannot read $f" >&2; exit 2; }; done
list=$(bash scripts/evidence-record.sh --list suites) || { echo "prepush-registry: evidence-record --list suites failed" >&2; exit 2; }
[[ -n "$list" ]] || { echo "prepush-registry: ZERO suites resolved -- refusing to pass over an empty set" >&2; exit 2; }
rc=0; n=0
while IFS= read -r s; do
  [[ -n "$s" ]] || continue
  n=$((n+1)); b=${s##*/}
  awk -F'\t' -v s="$s" '$1==s {f=1} END {exit !f}' "$W" || { echo "MISSING weights row: $s  ($W: '<suite><TAB><seconds>'; time it: time bash $s)" >&2; rc=1; }
  added=0; for a in ${@+"$@"}; do [[ "$a" == "$s" ]] && added=1; done
  (( added == 0 )) || awk -F'\t' -v s="$s" '$1==s {f=1} END {exit !f}' "$I" || { echo "MISSING suite-inputs row: $s  ($I: '<suite><TAB><pathspec>...', or '.' until measured)" >&2; rc=1; }
  case "$s" in _shared/probes/*-selftest.sh|scripts/tests/*-selftest.sh) grep -qF "| \`$b\` |" "$M" || { echo "MISSING mutation-baseline row: \`$b\`  ($M: '| \`$b\` | <cases> |' in sorted position, and bump the **total** row)" >&2; rc=1; } ;; esac
done <<< "$list"
sum=$(awk -F'|' '/^\| `[^`]+` \| [0-9]+ \|/ {gsub(/ /,"",$3); s+=$3} END {print s+0}' "$M")
tot=$(awk -F'|' '/^\| \*\*total\*\*/ {gsub(/[ *]/,"",$3); print $3}' "$M")
[[ -n "$tot" ]] || { echo "prepush-registry: no **total** row in $M" >&2; rc=1; }
[[ "$tot" == "$sum" ]] || { echo "MISMATCH $M: **total** row says ${tot:-none}, the rows sum to $sum" >&2; rc=1; }
[[ -f scripts/prepush-summary.sh ]] && { bash scripts/prepush-summary.sh lint >&2 || rc=1; }   # every registered selftest ends in a summary the trend gate counts (incident 2026-12-13 x2)
python3 -I -B scripts/counts.py --check >&2 || { echo "counts.py --check failed: python3 -I -B scripts/counts.py --write" >&2; rc=1; }
(( rc == 0 )) && echo "prepush-registry: $n suite(s) have weights, suite-inputs and baseline rows; total $tot = rows; counts current"
exit "$rc"
