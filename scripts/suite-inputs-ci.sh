#!/usr/bin/env bash
# suite-inputs-ci.sh -- CI step: trace the cached suites' REAL reads against their declared rows, so a pull request that adds an undeclared read
# to a cached suite is red HERE, not served a stale green by the cache and caught by master's verify run one push late.
# It runs scripts/suite-inputs-check.sh (strace) on the CACHED rows of benchmarks/suite-inputs.tsv: every selftest suite with a measured
# row (no `.`, no @git), the same set scripts/evidence-record.sh caches. A suite is traced only when it could have changed:
#   - ALL cached rows when benchmarks/suite-inputs.tsv, the tracer, the recorder, the wrapper or run-once.sh changed against the merge base
#     (a row, the tracer or the key changed: every suite is suspect), or with --all (push to master, no base);
#   - otherwise only the rows whose suite file or declared pathspecs changed (an unchanged suite has unchanged reads, and a changed one is a
#     cache MISS anyway, so tracing it costs one more run of that suite).
# With benchmarks/suite-inputs-shards.tsv present, --shard uses ITS suite->shard plan (balanced by measured seconds; scripts/tests/suite-inputs-shards-selftest.sh pins that
# every traced suite is in it exactly once); without the file (a scratch repo) it is the round-robin above.
# Missing strace is exit 64 (usage/environment) from the tracer, passed on: never a pass. The tracer exits 0 ok, 1 suite failed, 2 undeclared read or tool, 3 trace could not verify the row, 64 usage; each row leads with `suite-inputs: <row>: VERDICT=<class>`; any non-zero fails the step. Nothing to trace prints it and exits 0.
# --shard I/N keeps every N-th traced suite starting at I (0-based, in table order), so the job can be a matrix: the worst case (every row traced)
# is split across N runners, and a suite lands in exactly one shard. A shard with no suites says so and exits 0.
# Usage: suite-inputs-ci.sh [--tracer SCRIPT] [--base REF] [--all] [--list] [--shard I/N]   (--base default origin/master; --list prints the suites that WOULD be traced)
# provenance: candidate; ttl: 2027-03-05; pinning: true
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
base=origin/master all=0 list=0 shard='' shardset=0 tracer=scripts/suite-inputs-check.sh tsv=${SUITE_INPUTS_TSV:-benchmarks/suite-inputs.tsv} plan=${SUITE_INPUTS_SHARDS:-benchmarks/suite-inputs-shards.tsv}
while [ $# -gt 0 ]; do
  case $1 in
    --base) [ $# -ge 2 ] || { echo "suite-inputs-ci: --base wants a ref" >&2; exit 2; }; base=$2; shift 2 ;;
    --tracer) [ $# -ge 2 ] || { echo "suite-inputs-ci: --tracer wants a script" >&2; exit 2; }; tracer=$2; shift 2 ;;
    --all) all=1; shift ;; --list) list=1; shift ;;
    --shard) [ $# -ge 2 ] || { echo "suite-inputs-ci: --shard wants I/N" >&2; exit 2; }; shard=$2; shardset=1; shift 2 ;;
    *) echo "suite-inputs-ci: unknown argument $1" >&2; exit 2 ;;
  esac
done
if [ "$shardset" = 1 ]; then
  [ -n "$shard" ] || { echo "suite-inputs-ci: --shard wants I/N, got an empty value" >&2; exit 2; } # a CI matrix variable that arrived empty must not trace everything
  case $shard in [0-9]*/[0-9]*) ;; *) echo "suite-inputs-ci: --shard wants I/N, got $shard" >&2; exit 2 ;; esac
  case ${shard%/*}${shard#*/} in *[!0-9]*) echo "suite-inputs-ci: --shard wants I/N, got $shard" >&2; exit 2 ;; esac
  case ${shard#*/} in 0) echo "suite-inputs-ci: --shard I/N needs a denominator N >= 1, got $shard" >&2; exit 2 ;; esac
  case ${shard%/*}/${shard#*/} in 0/[1-9]*|[1-9]*/[1-9]*) ;; *) echo "suite-inputs-ci: --shard wants I/N as plain decimals without a leading zero, got $shard" >&2; exit 2 ;; esac
  [ ${#shard} -le 19 ] || { echo "suite-inputs-ci: --shard wants I/N that is too long, got $shard" >&2; exit 2; } # before any arithmetic: a huge number is a message, not a bash error
  [ "${shard#*/}" -ge 1 ] && [ "${shard%/*}" -lt "${shard#*/}" ] || { echo "suite-inputs-ci: --shard I/N needs 0 <= I < N, got $shard" >&2; exit 2; }
fi
[ -r "$tsv" ] || { echo "suite-inputs-ci: $tsv is not readable" >&2; exit 2; }
mb=""
if [ "$all" = 0 ]; then
  mb=$(git merge-base "$base" HEAD 2>/dev/null) || { echo "suite-inputs-ci: no merge base with $base (fetch-depth 0?)" >&2; exit 2; }
  if ! git diff --quiet "$mb" HEAD -- "$tsv" scripts/suite-inputs-check.sh scripts/evidence-record.sh scripts/gate-run-cached.sh scripts/run-once.sh scripts/suite-inputs-ci.sh; then all=1; fi
fi
suites=()
while IFS=$'\t' read -r -a f; do
  case "${f[0]:-}" in ''|'#'*|@*) continue ;; *-selftest.sh) ;; *) continue ;; esac
  specs=(); bad=0
  for w in "${f[@]:1}"; do case "$w" in .|@git) bad=1 ;; tool:*|@plain-strace|@warm-go|@untraceable*) ;; *) specs+=("$w") ;; esac; done
  [ "$bad" = 0 ] && [ ${#specs[@]} -gt 0 ] || continue
  if [ "$all" = 1 ] || ! git diff --quiet "$mb" HEAD -- "${f[0]}" ${specs[@]+"${specs[@]}"}; then suites+=("${f[0]}"); fi
done < "$tsv"
if [ -n "$shard" ]; then
  mine=(); k=0
  if [ -r "$plan" ]; then
    # the measured plan: suite -> shard, balanced by cost. A plan row naming a shard >= N would silently drop its suite, and a traced suite with
    # no row would land nowhere: both are exit 2 = red, never a quiet skip.
    declare -A pl=()
    while IFS=$'\t' read -r s i _; do
      case "$s" in ''|'#'*) continue ;; esac
      case "$i" in ''|*[!0-9]*) echo "suite-inputs-ci: $plan: bad shard '$i' for $s" >&2; exit 2 ;; esac
      [ "$i" -lt "${shard#*/}" ] || { echo "suite-inputs-ci: $plan: $s is on shard $i but the run has ${shard#*/} shards" >&2; exit 2; }
      [ -z "${pl[$s]+x}" ] || { echo "suite-inputs-ci: $plan: $s appears twice" >&2; exit 2; }
      pl[$s]=$i
    done < "$plan"
    for t in ${suites[@]+"${suites[@]}"}; do
      [ -n "${pl[$t]+x}" ] || { echo "suite-inputs-ci: $t is traced but has no row in $plan (add it, with its measured seconds)" >&2; exit 2; }
      [ "${pl[$t]}" -eq "${shard%/*}" ] && mine+=("$t")
    done
  else
    for t in ${suites[@]+"${suites[@]}"}; do [ $((k % ${shard#*/})) -eq "${shard%/*}" ] && mine+=("$t"); k=$((k + 1)); done
  fi
  suites=("${mine[@]+"${mine[@]}"}")
fi
if [ ${#suites[@]} -eq 0 ]; then echo "suite-inputs-ci: no cached row changed against ${mb:0:12}: nothing to trace" >&2; exit 0; fi
if [ "$list" = 1 ]; then printf '%s\n' ${suites[@]+"${suites[@]}"}; exit 0; fi
echo "suite-inputs-ci: tracing ${#suites[@]} cached suite(s)$([ "$all" = 1 ] && echo ' (all: a shared input changed or --all)')"
exec bash "$tracer" --tsv "$tsv" ${suites[@]+"${suites[@]}"}
