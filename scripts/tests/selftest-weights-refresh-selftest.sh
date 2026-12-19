#!/usr/bin/env bash
# selftest-weights-refresh-selftest.sh -- the per-suite timing of the selftest pool (scripts/evidence-record.sh, p380) and the weights proposal
# built on it (scripts/selftest-weights-refresh.py). Proven here, each by a case AND a mutation that turns it RED:
#   - the pool prints `<suite> ok <secs>s cold` (and `cached <secs>s cached`, `FAIL <secs>s cold`) when timing is on (SELFTEST_TIMES, or CI mode);
#     with it off the line is exactly the old one; the prefix `<suite> ok` always matches (mutation: the cold/cached marker dropped);
#   - fixture logs with known timings give the EXACT proposal and diff; a cached or failed line is no sample (mutation: cached counted);
#   - --check exits non-zero for a suite with no row (mutation: the missing-row check dropped) and for a shard predicted over the budget.
# provenance: candidate; ttl: 2027-06-30; pinning: true
# Hermetic: scratch directories only; the pool case runs a copy of the REAL evidence-record.sh over two fake suites.
# Usage: selftest-weights-refresh-selftest.sh [--mutations]   (the mutations run by default too; the flag is accepted for symmetry)
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd); root=$(cd "$here/../.." && pwd)
ER=$root/scripts/evidence-record.sh; RF=$root/scripts/selftest-weights-refresh.py
[ -r "$ER" ] && [ -r "$RF" ] || { echo "selftest-weights-refresh-selftest: subject scripts missing" >&2; exit 2; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE EVIDENCE_MAX_AGE EVIDENCE_CLEAN_ENV MAKEFLAGS MFLAGS CI GITHUB_ACTIONS GATE_CACHE GATE_CACHE_DIR GATE_CACHE_CI SELFTEST_JOBS SELFTEST_TIMES
tbase=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tbase=/tmp
T=$(mktemp -d "$tbase/swr-selftest.XXXXXX") || exit 2
trap 'case $T in */swr-selftest.*) rm -rf -- "$T" ;; esac' EXIT
OK=0; BAD=0
check() { if [ "$2" = "$3" ]; then OK=$((OK+1)); else BAD=$((BAD+1)); printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"; fi; }
tab=$'\t'

# ---- the pool: pool_emit on files of known content (exact), then a real pool over two fake suites -------------------------------------
pool_pure() { # SUBJECT: the three verdict kinds with timing on, then with it off
  local er=$1 d="$T/pd.$RANDOM"; mkdir -p "$d"
  printf 'ok\n' >"$d/0.out"; printf '12\n' >"$d/0.secs"
  printf 'cached\n    gate-cache: HIT x\n' >"$d/1.out"; printf '7\n' >"$d/1.secs"
  printf 'FAIL\nboom\n' >"$d/2.out"; printf '3\n' >"$d/2.secs"
  printf 'ok\n' >"$d/3.out"                                  # its timing file never written
  printf 'ok\n' >"$d/4.out"; printf 'abc\n' >"$d/4.secs"    # a non-numeric timing
  bash -c '
    eval "$(sed -n "/^pool_timing() {/,/^}/p;/^pool_emit() {/,/^}/p" "$1")"
    ci_cache_mode() { return 1; }
    POOL_D=$2
    SELFTEST_TIMES=1; pool_emit 0 ok; pool_emit 1 cached; pool_emit 2 fail; pool_emit 3 ok; pool_emit 4 ok
    SELFTEST_TIMES=; echo "--off"; pool_emit 0 ok; pool_emit 1 cached' _ "$er" "$d" 2>&1
}
want_pure=$(printf 'ok 12s cold\ncached 7s cached\n    gate-cache: HIT x\nFAIL 3s cold\nboom\nok ?s cold\nok ?s cold\n--off\nok\ncached\n    gate-cache: HIT x\n')
check "pool_emit: ok/cached/FAIL lines carry seconds and the cold|cached marker; timing off is the old line" "$want_pure" "$(pool_pure "$ER")"

pool_e2e() { # SUBJECT: a real pool, JOBS=2, two fake suites, timing on: prints the two suite lines and the summary
  local er=$1 c="$T/e2e.$RANDOM"; mkdir -p "$c/r/scripts/tests" "$c/tmp"
  cp "$root/scripts/run-once.sh" "$c/r/scripts/run-once.sh"
  awk '/^(SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("; if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"'"; print ")"; skip = 1; next }
       skip { if ($0 ~ /^\)/) skip = 0; next } { print }' "$er" >"$c/r/scripts/evidence-record.sh"
  printf '#!/usr/bin/env bash\nsleep 2\nexit 0\n' >"$c/r/scripts/tests/s01-selftest.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$c/r/scripts/tests/s02-selftest.sh"
  ( cd "$c/r" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
  ( cd "$c/r" && TMPDIR="$c/tmp" SELFTEST_JOBS=2 SELFTEST_TIMES=1 perl -e 'alarm shift; exec @ARGV' 120 bash scripts/evidence-record.sh --run selftests </dev/null 2>&1 ) \
    | sed -E 's/^(  s0[12]-selftest.sh) +(ok) ([0-9]+)s (cold|cached)$/\1 \2 N=\3 \4/' \
    | awk '/^  s01/ { split($3, a, "="); print $1, $2, (a[2] >= 2 && a[2] <= 9 ? "2..9" : "N=" a[2]), $4; next } /^  s02/ { split($3, a, "="); print $1, $2, (a[2] <= 1 ? "0..1" : "N=" a[2]), $4; next } { print }'
}
want_e2e=$(printf 's01-selftest.sh ok 2..9 cold\ns02-selftest.sh ok 0..1 cold\nselftests: 2 passed')
check "a real pool: each suite's own seconds and cold, the summary unchanged" "$want_e2e" "$(pool_e2e "$ER")"

# ---- the proposal: fixture logs with known timings give exact output --------------------------------------------------------------------
F="$T/fx"; mkdir -p "$F"
printf 'a.sh\nb.sh\nc.sh\ne.sh\n' >"$F/suites"
printf '# header\na.sh\t110\nb.sh\t20\norph.sh\t5\n' >"$F/weights"
printf '2026-12-17T10:00:00.0Z   a.sh ok 60s cold\n  b.sh ok 21s cold\n  c.sh ok 40s cold\n  c.sh cached 1s cached\n  e.sh cached 2s cached\nnoise 9s\n' >"$F/l1"
printf '  a.sh ok 80s cold\n  b.sh ok 25s cold\n  c.sh ok 50s cold\n  c.sh FAIL 3s cold\n' >"$F/l2"
printf 'shard 3\tmake selftests\t2026-12-17T10:00:00.0Z   a.sh ok 70s cold\n' >"$F/l3"
want_prop=$(printf '## proposed (3 suites, 3 measured cold)\na.sh\t70\nb.sh\t23\nc.sh\t45\n## diff\nstale\ta.sh\t110\t70\t3 samples\nmissing\tc.sh\t-\t45\nmissing\te.sh\t-\t-\norphan\torph.sh\t5\t-')
prop() { python3 -I -B "$1" --weights "$F/weights" --suites "$F/suites" "$F/l1" "$F/l2" "$F/l3" 2>&1; }
check "proposal + diff over fixture logs: exact (median of cold, cached and FAIL excluded, stale/missing/orphan named)" "$want_prop" "$(prop "$RF")"
# `?s`: a timing that was not written is skipped and counted, never a 0 s sample
printf 'a.sh\nb.sh\n' >"$F/suites3"; printf 'a.sh\t100\nb.sh\t20\n' >"$F/weights3"
printf '  a.sh ok ?s cold\n  a.sh ok 90s cold\n  b.sh ok ?s cold\n  b.sh ok ?s cold\n' >"$F/l4"
want_unk=$(printf '## proposed (2 suites, 1 measured cold)\na.sh\t90\nb.sh\t20\n## diff\nskipped\ta.sh\t1 unmeasured (?s) lines\nskipped\tb.sh\t2 unmeasured (?s) lines, no measurement')
unk() { python3 -I -B "$1" --weights "$F/weights3" --suites "$F/suites3" "$F/l4" 2>&1; }
check "?s lines are skipped and counted per suite; a suite with only ?s keeps its row (no proposal from them), never 0" "$want_unk" "$(unk "$RF")"
check "--check: a suite with only ?s lines and no row is missing (exit 1), not weighed 0" "1" "$(printf 'x.sh\n' >"$F/s4"; printf 'x.sh ok ?s cold\n' >"$F/l5"; printf 'a.sh\t1\n' >"$F/w4"; python3 -I -B "$RF" --check --weights "$F/w4" --suites "$F/s4" "$F/l5" >/dev/null 2>&1; echo $?)"
check "the proposal never writes the registry" "$(printf '# header\na.sh\t110\nb.sh\t20\norph.sh\t5')" "$(cat "$F/weights")"
chk() { python3 -I -B "$1" --check --weights "$F/weights" --suites "$F/suites" "${@:2}" >"$T/chk.out" 2>&1; echo "$?"; }
check "--check: a suite with no row exits 1" "1" "$(chk "$RF")"
check "--check: still 1 with logs when a suite has neither a row nor a cold sample (e.sh)" "1" "$(chk "$RF" "$F/l1" "$F/l2" "$F/l3")"
printf 'a.sh\nb.sh\n' >"$F/suites2"; printf 'a.sh\t110\nb.sh\t20\n' >"$F/weights2"
chk2() { python3 -I -B "$1" --check --weights "$F/weights2" --suites "$F/suites2" "${@:2}" >"$T/chk.out" 2>&1; echo "$?"; }
check "--check: every suite weighed, heaviest shard 110 s <= 120 s: exit 0" "0" "$(chk2 "$RF" --shards 2)"
check "--check: heaviest shard 110 s over a 100 s budget: exit 1" "1" "$(chk2 "$RF" --shards 2 --budget 100)"
check "--check: one shard holds 130 s: exit 1 at the default 120 s" "1" "$(chk2 "$RF" --shards 1)"
check "an unreadable suite list is exit 2, never a pass" "2" "$(python3 -I -B "$RF" --check --weights "$F/weights" --suites "$F/none" >/dev/null 2>&1; echo $?)"

# ---- sub-second suites (0s samples), a weight of 0, an absurd sample: the floor, the refusal, the ceiling ------------------------------------
printf 'z.sh\n' >"$F/sz"; printf 'z.sh\t10\n' >"$F/wz"; printf 'z.sh ok 0s cold\nz.sh ok 0s cold\nz.sh ok 3s cold\n' >"$F/lz"
zprop() { python3 -I -B "$1" --weights "$F/wz" --suites "$F/sz" "$F/lz" 2>&1 | awk -F'\t' '$1=="z.sh"&&NF==2{print $2}'; }
check "samples (0,0,3) for a suite weighted 10 propose a weight of at least 1 (never 0)" "1" "$(zprop "$RF")"
printf 'z.sh\t0\n' >"$F/wzero"
check "a weight of 0 in the registry is refused: exit 2, never read as free" "2" "$(python3 -I -B "$RF" --check --weights "$F/wzero" --suites "$F/sz" >/dev/null 2>&1; echo $?)"
printf 'z.sh ok 99999s cold\nz.sh ok 4s cold\n' >"$F/labs"
zabs() { python3 -I -B "$1" --weights "$F/wz" --suites "$F/sz" "$F/labs" 2>&1 | tr '\t\n' ' '; }
check "an absurd sample (99999 s) is rejected and counted, the sane one stands" "## proposed (1 suites, 1 measured cold) z.sh 4 ## diff stale z.sh 10 4 1 samples rejected z.sh 1 samples over 600 s " "$(zabs "$RF")"

# ---- mutations: ONE change at a time to a scratch copy; the guarding case must go RED -----------------------------------------------------
zrefuse() { python3 -I -B "$1" --check --weights "$F/wzero" --suites "$F/sz" >/dev/null 2>&1; echo "$?"; }
mut() { # NAME FILE OLD NEW CASE-FUNCTION WANT: apply, require the text existed, rerun the case, require it to DIFFER from the control
  local name=$1 file=$2 old=$3 new=$4 fn=$5 want=$6 m got; m="$T/mut.$name"
  python3 -I -B - "$file" "$m" "$old" "$new" <<'PY' || { BAD=$((BAD+1)); echo "FAIL mutation $name: the mutated text is not in the subject"; return; }
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  got=$($fn "$m")
  if [ "$got" = "$want" ]; then BAD=$((BAD+1)); echo "FAIL mutation $name stayed GREEN"; else OK=$((OK+1)); fi
}
mut nofloor "$RF" 'max(MIN_WEIGHT, int(statistics.median(v) + 0.5))' 'int(statistics.median(v) + 0.5)' zprop "1"
mut noceiling "$RF" 'if int(secs) > MAX_SAMPLE:' 'if False:' zabs "$(zabs "$RF")"
mut nozerorefusal "$RF" 'if float(parts[1]) < MIN_WEIGHT:' 'if False:' zrefuse "2"
mut nomarker "$ER" 'if [[ $kind == cached ]]; then mark=cached; fi' ':' pool_pure "$want_pure"
mut cachedcounted "$RF" 'if kind == "ok" and mark == "cold":' 'if kind in ("ok", "cached"):' prop "$want_prop"
mut unknownaszero "$RF" 'if secs == "?":' 'if False:' unk "$want_unk"
chk_missing() { python3 -I -B "$1" --check --weights "$F/weights" --suites "$F/suites" >/dev/null 2>&1; echo "$?"; }
mut nomissingcheck "$RF" 'missing = sorted(s for s in listed if s not in new)  # no row' 'missing = []  # no row' chk_missing "1"
mut pooluknownzero "$ER" "secs='?' ;; esac" "secs=0 ;; esac" pool_pure "$want_pure"
mut notiming "$ER" 'printf '"'"'%s\n'"'"' "$((SECONDS - t0))" >"$POOL_D/$k.secs"' ':' pool_e2e "$want_e2e"

echo "selftest-weights-refresh-selftest: $OK ok, $BAD failed"
echo "gate-count: $OK"
[ "$BAD" -eq 0 ]
