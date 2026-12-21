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
# MUTATION CASES: one planted change per COPY of forward-clock-check.sh; the key fixture (a suite that reads the clock and is a time bomb a
# year ahead) must go RED: the real gate refuses it (rc 1), the mutant accepts it (rc 0).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
chk="$here/../forward-clock-check.sh"
printf '%s\n' '[[ "$(date +%s)" -lt $(( $(/bin/date +%s) + 100 * 86400 )) ]] || { echo "FAIL time bomb"; exit 1; }' >"$tmp/bomb.sh"
printf '%s\n' "$tmp/bomb.sh" >"$tmp/bomb.list"
mutant() { # name old new : the mutated copy must accept (rc 0) the bomb that the real gate refuses (rc 1)
  local d="$tmp/m-$1" real=0 mut=0 rc; local m="$d/scripts/mut.sh"; mkdir -p "$d/scripts"  # inside its own fixture root: dirname/.. is $d, never a shared temp dir
  if ! OLD="$2" NEW="$3" SRC="$chk" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$chk" "$m"; then
    echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; bad=1; return 0
  fi
  bash "$chk" --days 365 --suites "$tmp/bomb.list" >/dev/null 2>&1; rc=$?; [[ $rc -eq 1 ]] && real=1
  bash "$m" --days 365 --suites "$tmp/bomb.list" >/dev/null 2>&1; rc=$?; [[ $rc -eq 0 ]] && mut=1  # exact rc: a crashed mutant (rc 2, 127) is not RED
  if [[ $real -eq 1 && $mut -eq 1 ]]; then echo "MUTATION-RED: $1"; else echo "FAIL [mutation $1 not RED] (real refuses=$real, mutant accepts=$mut)"; bad=1; fi
}
# 1. the flipped verdict no longer counted -> a time bomb is reported but the gate stays green
mutant flip-not-counted 'else fail=$((fail + 1)); echo "FAIL $key +${d}d: rc' 'else echo "FAIL $key +${d}d: rc'
# 2. the clock offset not handed to the suite -> every suite sees today's clock and no bomb can flip
mutant offset-not-applied 'FAKE_CLOCK_OFFSET_DAYS="$2" "${cmd[@]}"' 'FAKE_CLOCK_OFFSET_DAYS="0" "${cmd[@]}"'
# 3. every red-ahead suite filed as RED0 -> a bomb that is green today is excused as "red for another reason"
mutant red0-swallows-bomb 'if [[ $rc0 -ne 0 ]]; then red0=$((red0 + 1))' 'if true; then red0=$((red0 + 1))'
if [[ $bad -eq 0 ]]; then echo "forward-clock-suites-selftest: $n ok, 0 failed"; else echo "forward-clock-suites-selftest: 0 ok, 1 failed"; exit 1; fi
