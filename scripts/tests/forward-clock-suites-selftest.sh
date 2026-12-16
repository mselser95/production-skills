#!/usr/bin/env bash
# forward-clock-suites-selftest.sh -- the date time-bomb guard on the real suites: the cheap tier of scripts/forward-clock-suites.txt
# (weight <= 12 s in benchmarks/selftest-weights.tsv) runs through scripts/forward-clock-check.sh with the clock 365 days ahead and must
# stay green. A suite that compares a dated fixture to the real clock (2026-12-14: eval-promotion-selftest) flips here a year before it
# flips on master. The full list at +30 and +365 is `make forward-clock`. One line per suite, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the 12 s tier cut and the +365 horizon are the hypothesis of the subject.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fwdclock-suites.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
n=0
while IFS= read -r l; do
  l="${l%%#*}"; [[ "$l" == *[![:space:]]* ]] || continue
  read -r path cap <<<"$l"; w="$(awk -F'\t' -v s="${path%%#*}" '$1 == s { print $2 }' "$root/benchmarks/selftest-weights.tsv")"
  [[ -n "$w" && "$w" -le 12 ]] && { echo "$path${cap:+ $cap}" >>"$tmp/fast.txt"; n=$((n + 1)); }
done <"$here/../forward-clock-suites.txt"
[[ $n -ge 5 ]] || { echo "FAIL the cheap tier has $n suites (want >= 5): the list or the weights moved"; echo "forward-clock-suites-selftest: 0 ok, 1 failed"; exit 1; }
# One forward-clock-check per suite in a bounded pool (FWDCLOCK_JOBS, default min(4, cpus)); each has its own shim dir and log, and the
# blocks are printed in LIST order, so the verdict lines are those of the serial run. A suite the pool lost (no rc file) is a FAIL.
jobs="${FWDCLOCK_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"; [[ "$jobs" =~ ^[1-9][0-9]?$ ]] || jobs=2; [[ $jobs -le 4 ]] || jobs=4
mkdir "$tmp/r"; i=0
while IFS= read -r l; do i=$((i + 1)); printf '%s\n' "$l" >"$tmp/r/$i.suite"; done <"$tmp/fast.txt"
export tmp here; printf '%s\n' $(seq 1 "$i") | xargs -P "$jobs" -I{} bash -c \
  'bash "$here/../forward-clock-check.sh" --days 365 --suites "$tmp/r/{}.suite" >"$tmp/r/{}.out" 2>&1; echo $? >"$tmp/r/{}.rc"'
bad=0
for k in $(seq 1 "$i"); do
  rc="$(cat "$tmp/r/$k.rc" 2>/dev/null || echo lost)"
  grep -E '^(ok|FAIL|RED0|skip) ' "$tmp/r/$k.out" 2>/dev/null | cut -c1-200
  [[ "$rc" == 0 ]] || { bad=1; [[ "$rc" != lost ]] || echo "FAIL suite $k: the pool lost it (no verdict)"; }
done
if [[ $bad -eq 0 ]]; then echo "forward-clock-suites-selftest: $n ok, 0 failed"; else echo "forward-clock-suites-selftest: 0 ok, 1 failed"; exit 1; fi
