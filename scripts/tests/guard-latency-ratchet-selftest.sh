#!/usr/bin/env bash
# guard-latency-ratchet-selftest.sh -- scripts/guard-latency-ratchet.py (ratchet on the destructive guard's cold start).
# Fixtures (the ratio is INJECTED with --ratio, so no timing): a ratio within budget passes; over budget (> baseline * 1.25) is ADVISORY (exit 0, WARN) and goes RED only with --strict-timing;
# --update refuses to raise any metric and only lowers; static growth (> 10 % bytes, > 10 % re.compile count) goes RED, growth within 10 % passes;
# the real baseline holds against the real guard (static only). One mutant per rule (the rule removed from a copy of the checker)
# must let its fixture through: the selftest then catches it and prints MUTATION-RED.
# Why: a 63 ms hook on every Bash call regresses silently unless its size and cold start are ratcheted.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: the checker header (budget 25 % time, 10 % static, update lowers only) -- candidate, pinning: false, ttl: 2027-06-30
# shellcheck disable=SC2015,SC2181  # pass/fail helpers always return 0; $? is read after a heredoc command
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$here/scripts/guard-latency-ratchet.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/guard-lat.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 out: $(head -c 200 <<<"${4:-}")"; fi; }
mkbase() { printf 'metric\tvalue\nratio\t%s\nbytes\t%s\nrecompiles\t%s\n' "${1:-5.000}" "${2:-1000}" "${3:-10}" >"$tmp/base.tsv"; }
mkguard() { # <bytes-of-padding> <re.compile calls>
  { for ((i = 0; i < $2; i++)); do echo "import re; R$i = re.compile('x')"; done; head -c "$1" /dev/zero | tr '\0' '#'; echo; } >"$tmp/guard.py"; }
run() { local p="$1"; shift; out="$(python3 -I -B "$p" --baseline "$tmp/base.tsv" --guard "$tmp/guard.py" "$@" 2>&1)"; rc=$?; }
# base: 1000 bytes / 10 compiles. mkguard 780 10 -> 10*30 + 780 + 1 = ~1081... use exact sizes below via wc
mkguard 700 10; sz=$(wc -c <"$tmp/guard.py" | tr -d ' ')
mkbase 5.000 "$sz" 10
scen() { # run every rule's fixture against checker $1; sets nothing, echoes failures count of wrong results
  local c="$1" w=0
  mkbase 5.000 "$sz" 10; mkguard 700 10
  run "$c" --ratio 6.2;  [[ $rc == 0 ]] || w=$((w + 1))                      # within 25 %
  run "$c" --ratio 6.3;  [[ $rc == 0 && "$out" == *WARN* ]] || w=$((w + 1))  # over budget: advisory, exit 0 and WARN
  run "$c" --ratio 6.3 --strict-timing;  [[ $rc == 1 ]] || w=$((w + 1))      # over budget, strict: RED
  run "$c" --ratio 4.0 --update; cp "$tmp/base.tsv" "$tmp/after.tsv"; [[ $rc == 0 ]] && grep -q $'ratio\t4.000' "$tmp/after.tsv" || w=$((w + 1))  # lowers
  mkbase 5.000 "$sz" 10
  run "$c" --ratio 5.5 --update; [[ $rc == 1 ]] || w=$((w + 1))              # raise refused
  grep -q $'ratio\t5.000' "$tmp/base.tsv" || w=$((w + 1))                    # and the file untouched
  mkguard 700 11; run "$c" --static-only; [[ $rc == 0 ]] || w=$((w + 1))     # +1 compile of 10 = 10 % exactly: within (sz grows a little)
  mkguard 700 12; run "$c" --static-only; [[ $rc == 1 ]] || w=$((w + 1))     # +20 % compiles
  mkguard 1500 10; run "$c" --static-only; [[ $rc == 1 ]] || w=$((w + 1))    # bytes > +10 %
  mkbase 5.000 "$((sz + 500))" 10; mkguard 700 10                            # ratio higher, bytes lower: the update must still refuse
  run "$c" --ratio 5.5 --update; [[ $rc == 1 ]] || w=$((w + 1))
  grep -q $'ratio\t5.000' "$tmp/base.tsv" || w=$((w + 1))
  mkbase 5.000 "$sz" 10
  run "$c" --ratio 5.0 --update; [[ $rc == 1 ]] || w=$((w + 1))              # nothing lower: refused, not silently ok
  printf 'pass\n' >"$tmp/guard.py"; mkbase 99 1000 10                       # a guard that is as cheap as the floor: ratio ~1 (normalised)
  run "$c" --runs 3; r=$(sed -n 's/.*ratio=\([0-9.]*\) .*/\1/p' <<<"$out")
  python3 -I -c "import sys; sys.exit(0 if 0.5 <= float(sys.argv[1] or 0) <= 3 else 1)" "$r" || w=$((w + 1))
  echo "$w"
}
# ---- fixtures, one by one, against the real checker
mkbase 5.000 "$sz" 10; mkguard 700 10
run "$chk" --ratio 6.2;  want "ratio within budget (6.2 <= 5.0*1.25)" 0 "$rc" "$out" "ok guard-latency"
run "$chk" --ratio 6.3;  want "advisory timing over budget (6.3 > 6.25) exits 0" 0 "$rc" "$out" "WARN guard-latency"
run "$chk" --ratio 6.3 --strict-timing;  want "--strict-timing over budget exits 1" 1 "$rc" "$out" "ratio 6.300"
run "$chk" --ratio 5.5 --update; want "--update refuses to raise the ratio" 1 "$rc" "$out" "refuses to raise ratio"
grep -q $'ratio\t5.000' "$tmp/base.tsv" && pass "refused update left the baseline untouched" || fail "refused update left the baseline untouched"
run "$chk" --ratio 5.0 --update; want "--update with nothing lower changes nothing" 1 "$rc" "$out" "nothing lower"
run "$chk" --ratio 4.0 --update; want "--update lowers" 0 "$rc" "$out" "lowered: ratio"
grep -q $'ratio\t4.000' "$tmp/base.tsv" && pass "lowered ratio stored" || fail "lowered ratio stored"
mkbase 5.000 "$sz" 10; mkguard 700 12; run "$chk" --static-only; want "static growth: re.compile count +20 %" 1 "$rc" "$out" "recompiles"
mkguard 1500 10; run "$chk" --static-only; want "static growth: bytes over +10 %" 1 "$rc" "$out" "bytes"
mkguard 700 10; run "$chk" --static-only; want "static unchanged" 0 "$rc" "$out" "ok guard-latency"
mkguard 700 10; mkbase 5.000 "$sz" 10; run "$chk" --update --static-only; want "update on unchanged static refuses (nothing lower)" 1 "$rc" "$out" "nothing lower"
# real baseline vs real guard, static only
out="$(python3 -I -B "$chk" --root "$here" --static-only 2>&1)"; rc=$?; want "real guard within its static baseline" 0 "$rc" "$out" "ok guard-latency"
# a real timing run is smoke-tested for shape only (noisy host): it must print a ratio line and finish
out="$(python3 -I -B "$chk" --root "$here" --runs 3 2>&1)"; rc=$?; [[ "$out" == *"ratio="* || "$out" == *"ratio "* ]] && pass "real timing run reports a ratio" || fail "real timing run reports a ratio" "$out"
# ---- the unmutated checker is right on every scenario
w=$(scen "$chk"); [[ "$w" == 0 ]] && pass "scenario table: 0 wrong against the real checker" || fail "scenario table" "$w wrong"
# ---- mutants: each removes ONE rule from a copy; the scenario table must go wrong (caught -> MUTATION-RED)
mutant() { # <name> <python replace-from> <replace-to>
  python3 -I -B - "$chk" "$tmp/mut.py" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  [[ $? == 0 ]] || { fail "mutant $1: target text not found in the checker"; return; }
  local w; w=$(scen "$tmp/mut.py")
  [[ "$w" -gt 0 ]] && { pass "mutant $1 caught"; echo "MUTATION-RED $1"; } || fail "mutant $1 SURVIVED" "scenario table did not notice"
}
mutant time-tolerance 'TIME_TOL = 1.25' 'TIME_TOL = 100.0'
mutant static-bytes-tolerance 'cur[m] > base[m] * STATIC_TOL' 'cur[m] > base[m] * 100 and m != "bytes"'
mutant static-compile-tolerance 'STATIC_TOL = 1.10' 'STATIC_TOL = 100.0'
mutant update-may-raise 'if cur[m] > base[m]:' 'if False:'
mutant update-nothing-lower-is-ok 'print("guard-latency: nothing lower than the baseline; unchanged")
            return 1' 'print("guard-latency: nothing lower than the baseline; unchanged")
            return 0'
mutant timing-fails-by-default 'if a.strict_timing:' 'if True:'
mutant no-normalisation 'return statistics.median(g) / statistics.median(f)' 'return statistics.median(g)'
echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
