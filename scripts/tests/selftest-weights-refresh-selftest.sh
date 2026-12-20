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


# ---- all samples over the ceiling: --check fails loudly; the boundary 600 kept / 601 rejected ----------------------------------------------
printf 'h.sh\nk.sh\n' >"$F/sh"; printf 'h.sh\t5\nk.sh\t5\n' >"$F/wh"
printf 'h.sh ok 601s cold\nh.sh ok 9999s cold\nk.sh ok 601s cold\nk.sh ok 50s cold\n' >"$F/lh"
hchk() { python3 -I -B "$1" --check --weights "$F/wh" --suites "$F/sh" "$F/lh" >"$T/h.out" 2>&1; echo "$?:$(grep -c '^CHECK h.sh all samples over ceiling' "$T/h.out"):$(grep -c '^CHECK k.sh' "$T/h.out")"; }
check "--check: a suite whose samples are ALL over 600 s fails (exit 1, one CHECK line); one with an accepted sample does not" "1:1:0" "$(hchk "$RF")"
printf 'h.sh ok 600s cold\nk.sh ok 600s cold\n' >"$F/lb600"; printf 'h.sh ok 601s cold\nk.sh ok 601s cold\n' >"$F/lb601"
bchk() { python3 -I -B "$1" --check --shards 2 --budget 100000 --weights "$F/wh" --suites "$F/sh" "$2" >/dev/null 2>&1; echo $?; }
check "boundary: a 600 s sample is kept (--check exit 0)" "0" "$(bchk "$RF" "$F/lb600")"
check "boundary: a 601 s sample is rejected (--check exit 1, all samples over ceiling)" "1" "$(bchk "$RF" "$F/lb601")"
hchk601() { bchk "$1" "$F/lb601"; }
hchk600() { bchk "$1" "$F/lb600"; }

# ---- the ONE shared weights validation: a 0.4 row (and a non-finite one) is exit 2 in every reader ----------------------------------------
V=$root/scripts/weights-validate.py; SM=$root/scripts/shard-model.py; TB=$root/scripts/time-budget-check.py
printf 'z.sh\t0.4\n' >"$F/w04"; printf 'z.sh\tnan\n' >"$F/wnan"; printf 'z.sh\tinf\n' >"$F/winf"; printf '0\tz.sh\n' >"$F/plan"
printf 'z.sh\t2.5\n' >"$F/wok"
check "weights-validate: 0.4 / nan / inf rows exit 2, a 2.5 row exits 0" "2 2 2 0" "$(for f in w04 wnan winf wok; do python3 -I -B "$V" "$F/$f" >/dev/null 2>&1; printf '%s ' $?; done | sed 's/ $//')"
rd_refresh() { python3 -I -B "$1" --check --weights "$F/w04" --suites "$F/sz" >/dev/null 2>&1; echo $?; }
rd_shard() { python3 -I -B "$1" check "$F/plan" --weights "$F/w04" --model "$root/benchmarks/shard-model.tsv" >/dev/null 2>&1; echo $?; }
rd_budget() { python3 -I -B "$1" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$F/w04" >/dev/null 2>&1; echo $?; }
check "refresh reader: a 0.4 row is exit 2" "2" "$(rd_refresh "$RF")"
check "shard-model reader: a 0.4 row is exit 2" "2" "$(rd_shard "$SM")"
check "time-budget reader: a 0.4 row is exit 2" "2" "$(cp "$F/w04" "$F/w04b"; python3 -I -B "$TB" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$F/w04b" >/dev/null 2>&1; echo $?)"
rd_shell() { # SUBJECT evidence-record.sh: a scratch repo with one fake suite; the weights file is $2
  local er=$1 w=$2 c="$T/sh.$RANDOM"; mkdir -p "$c/r/scripts/tests" "$c/r/benchmarks"
  cp "$root/scripts/run-once.sh" "$c/r/scripts/"
  awk '/^(SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("; if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"'"; print ")"; skip = 1; next }
       skip { if ($0 ~ /^\)/) skip = 0; next } { print }' "$er" >"$c/r/scripts/evidence-record.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$c/r/scripts/tests/s01-selftest.sh"
  cp "$w" "$c/r/benchmarks/selftest-weights.tsv"
  ( cd "$c/r" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
  ( cd "$c/r" && bash scripts/evidence-record.sh --shard-plan 2 >/dev/null 2>&1 </dev/null; echo $? )
}
printf 'scripts/tests/s01-selftest.sh\t0.4\n' >"$F/ws04"; printf 'scripts/tests/s01-selftest.sh\t3\n' >"$F/ws3"
# ---- the PARITY BATTERY: every reader of selftest-weights.tsv gives the same accept (0) / refuse (2) on every row --------------------------
# Readers: weights-validate.py; shard-model.py and time-budget-check.py beside the module AND as a lone copy (the verbatim fallback); the awk block
# of evidence-record.sh (and, byte-identical, prepush-guard.sh, land-lock.sh, selftest-weights.sh); the real evidence-record.sh --shard-plan; the refresh
# script; ci-durations.py; evalsel.py. The rule is documented in weights-validate.py. shard-model / time-budget exit 1 = it READ the file and found a
# budget/plan finding (an accept for this battery); 2 = it refused the file.
blk() { awk -v b="$2" -v e="$3" 'index($0, b) { on = 1 } on { print } index($0, e) { on = 0 }' "$1"; }
AW=$(blk "$ER" 'weights-awk:begin' 'weights-awk:end')
cks() { printf '%s' "$1" | cksum | awk '{print $1 ":" $2}'; }
check "the awk block is byte-identical in evidence-record.sh, prepush-guard.sh, land-lock.sh, selftest-weights.sh and prepush-registry.sh" "1" "$(for f in prepush-guard.sh land-lock.sh selftest-weights.sh prepush-registry.sh; do cks "$(blk "$root/scripts/$f" 'weights-awk:begin' 'weights-awk:end')"; done | sort -u | { read -r a; read -r b; [ -z "$b" ] && [ "$a" = "$(cks "$AW")" ] && echo 1 || echo 0; })"
PYB=$(blk "$V" 'weights-py:begin' 'weights-py:end')
check "the python fallback block is byte-identical in weights-validate.py, shard-model.py, time-budget-check.py and ci-durations.py" "1 1 1" "$(for f in shard-model.py time-budget-check.py ci-durations.py; do if [ "$(blk "$root/scripts/$f" 'weights-py:begin' 'weights-py:end')" = "$PYB" ]; then printf '1 '; else printf '0 '; fi; done | sed 's/ $//')"
mkdir -p "$T/lone-sm" "$T/lone-tb" "$T/evr/benchmarks" "$T/evr/scripts"; cp "$SM" "$T/lone-sm/"; cp "$TB" "$T/lone-tb/"; cp "$V" "$T/evr/scripts/"
HL=$T/harness.py
cat >"$HL" <<'PY'
import importlib.util, sys
def load(p):
    sp = importlib.util.spec_from_file_location("m", p); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
which, path, arg = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    if which == "ci":
        load(path).read_weights(arg)
    else:
        load(path).read_weights(arg)
except SystemExit as e:
    sys.exit(2 if e.code not in (0, None) else 0)
PY
rb_v() { python3 -I -B "$V" "$1" >/dev/null 2>&1; echo $?; }
rb_sm() { python3 -I -B "$SM" check "$F/plan" --weights "$1" --model "$root/benchmarks/shard-model.tsv" >/dev/null 2>&1; r=$?; [ "$r" = 1 ] && r=0; echo $r; }
rb_sml() { python3 -I -B "$T/lone-sm/shard-model.py" check "$F/plan" --weights "$1" --model "$root/benchmarks/shard-model.tsv" >/dev/null 2>&1; r=$?; [ "$r" = 1 ] && r=0; echo $r; }
rb_tb() { python3 -I -B "$TB" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$1" >/dev/null 2>&1; r=$?; [ "$r" = 1 ] && r=0; echo $r; }
rb_tbl() { python3 -I -B "$T/lone-tb/time-budget-check.py" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$1" >/dev/null 2>&1; r=$?; [ "$r" = 1 ] && r=0; echo $r; }
rb_awk() { LC_ALL=C awk -v wf="$1" "$AW"$'\nBEGIN { if (wload(wf)) exit 2 }' >/dev/null 2>&1; echo $?; }
rb_rf() { python3 -I -B "$RF" --check --weights "$1" --suites "$F/sz" >/dev/null 2>&1; echo $?; }
rb_ci() { python3 -I -B "$HL" ci "$root/scripts/ci-durations.py" "$1" >/dev/null 2>&1; echo $?; }
mkdir -p "$T/lone-ci"; cp "$root/scripts/ci-durations.py" "$T/lone-ci/"
rb_cil() { python3 -I -B "$HL" ci "$T/lone-ci/ci-durations.py" "$1" >/dev/null 2>&1; echo $?; }
rb_ev() { cp "$1" "$T/evr/benchmarks/selftest-weights.tsv"; python3 -I -B -c "
import importlib.util, sys
sp = importlib.util.spec_from_file_location('m', sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
try: m.read_weights(sys.argv[2])
except SystemExit as e: sys.exit(2 if e.code not in (0, None) else 0)
" "$root/benchmarks/prepush-recall/evalsel.py" "$T/evr" >/dev/null 2>&1; echo $?; }
rb_er() { sed 's#z\.sh#scripts/tests/s01-selftest.sh#g' "$1" >"$F/wer"; rd_shell "$ER" "$F/wer"; }
READERS="rb_v rb_sm rb_sml rb_tb rb_tbl rb_awk rb_rf rb_ci rb_cil rb_ev rb_er"
# label|want|file content (printf %b). A row that must be accepted carries a valid z.sh row; the 0 / 2 is the shared verdict.
BAT=(
 'one second|0|z.sh\t1\n'
 'integer|0|z.sh\t93\n'
 'decimal|0|z.sh\t2.5\n'
 'one point zero|0|z.sh\t1.0\n'
 'no final newline|0|z.sh\t3'
 'blank lines|0|\n\nz.sh\t3\n\n'
 'blank line of spaces and tabs|0|  \t \nz.sh\t3\n'
 'comment line|0|# a comment\nz.sh\t3\n'
 'indented comment|0|  \t# a comment\nz.sh\t3\n'
 'leading space in the name|0|z.sh\t3\n z.sh\t5\n'
 'plus sign|2|z.sh\t+5\n'
 'trailing dot|2|z.sh\t1.\n'
 'leading dot|2|z.sh\t.5\n'
 'underscore|2|z.sh\t1_000\n'
 'arabic-indic digit|2|z.sh\t\xd9\xa5\n'
 'fullwidth digit|2|z.sh\t\xef\xbc\x95\n'
 'exponent 1e1|2|z.sh\t1e1\n'
 'exponent 1e3|2|z.sh\t1e3\n'
 'trailing tab|2|z.sh\t5\t\n'
 'trailing space|2|z.sh\t5 \n'
 'leading space in the number|2|z.sh\t 5\n'
 'header line|2|suite\tseconds\nz.sh\t3\n'
 'empty name|2|z.sh\t3\n\t5\n'
 'CRLF|2|z.sh\t3\r\n'
 'CR in a comment|2|# c\r\nz.sh\t3\n'
 'NEL in a row|2|z.sh\t3\n\xc2\x85\n'
 'NEL in a comment|2|z.sh\t3\n# a\xc2\x85b\n'
 'U+2028 in a comment|2|z.sh\t3\n# a\xe2\x80\xa8b\n'
 'U+2028 in a row|2|z.sh\t3\nq.sh\xe2\x80\xa85\n'
 'form feed line|2|z.sh\t3\n\f\n'
 'empty file|2|'
 'comment-only file|2|# only a comment\n'
 'blank-only file|2|\n\n'
 'zero|2|z.sh\t0\n'
 'zero point four|2|z.sh\t0.4\n'
 'zero point nine nine|2|z.sh\t0.99\n'
 'negative|2|z.sh\t-1\n'
 'nan|2|z.sh\tnan\n'
 'inf|2|z.sh\tinf\n'
 'extra column|2|z.sh\t5\textra\n'
 'one column|2|z.sh\n'
 'four hundred digits|2|z.sh\t'"$(printf '9%.0s' $(seq 400))"'\n'
)
bat() { # prints the "label: got" of every row where a reader disagrees with the shared verdict, then the row count
  local row label want content r got n=0 bad=""
  for row in "${BAT[@]}"; do
    IFS='|' read -r label want content <<<"$row"; printf "$content" >"$F/wbat"; n=$((n+1))
    for r in $READERS; do got=$($r "$F/wbat"); [ "$got" = "$want" ] || bad="$bad [$label: $r=$got want $want]"; done
  done
  printf '%s rows%s' "$n" "$bad"
}
rd_shell04() { rd_shell "$1" "$F/ws04"; }
check "evidence-record --shard-plan reader: a 0.4 row is exit 2" "2" "$(rd_shell04 "$ER")"
check "PARITY: all 11 readers give the shared accept/refuse verdict on every one of the 42 rows" "42 rows" "$(bat)"
check "evidence-record --shard-plan reader: a valid 3 s row plans (exit 0)" "0" "$(rd_shell "$ER" "$F/ws3")"

# ---- mutations: ONE change at a time to a scratch copy; the guarding case must go RED -----------------------------------------------------
zrefuse() { python3 -I -B "$1" "$F/wzero" >/dev/null 2>&1; echo "$?"; }
mut() { # NAME FILE OLD NEW CASE-FUNCTION WANT: apply, require the text existed, rerun the case, require it to DIFFER from the control
  local name=$1 file=$2 old=$3 new=$4 fn=$5 want=$6 m got; m="$T/mut.$name"; cp "$root/scripts/weights-validate.py" "$T/weights-validate.py"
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
mut nozerorefusal "$V" 'if v < MIN_WEIGHT:' 'if False:' zrefuse "2"
mut nomarker "$ER" 'if [[ $kind == cached ]]; then mark=cached; fi' ':' pool_pure "$want_pure"
mut cachedcounted "$RF" 'if kind == "ok" and mark == "cold":' 'if kind in ("ok", "cached"):' prop "$want_prop"
mut unknownaszero "$RF" 'if secs == "?":' 'if False:' unk "$want_unk"
chk_missing() { python3 -I -B "$1" --check --weights "$F/weights" --suites "$F/suites" >/dev/null 2>&1; echo "$?"; }
mut nomissingcheck "$RF" 'missing = sorted(s for s in listed if s not in new)  # no row' 'missing = []  # no row' chk_missing "1"
mut pooluknownzero "$ER" "secs='?' ;; esac" "secs=0 ;; esac" pool_pure "$want_pure"
mut notiming "$ER" 'printf '"'"'%s\n'"'"' "$((SECONDS - t0))" >"$POOL_D/$k.secs"' ':' pool_e2e "$want_e2e"
mut allrejectedsilent "$RF" 'over = [s for s in listed if rejected.get(s) and s not in med]' 'over = []' hchk "1:1:0"
mut ceiling600 "$RF" 'if int(secs) > MAX_SAMPLE:' 'if int(secs) >= MAX_SAMPLE:' hchk600 "0"
mut sharedvalbypass_refresh "$RF" 'return _wv.load_weights(path)' 'return {"z.sh": 1.0}' rd_refresh "2"
# the 1 + 2 + 3 + 4 round: the lone-copy fallbacks, the strict byte rule, the empty file, and every reader routed through the shared rule
printf '# c\r\nz.sh\t3\n' >"$F/mcr"; printf 'z.sh\t3\n# a\xe2\x80\xa8b\n' >"$F/mu2028"; printf '' >"$F/mempty"; printf 'z.sh\t+5\n' >"$F/mplus"; printf 'z.sh\t0.4\n' >"$F/mlow"
mkdir -p "$T/mu-sm" "$T/mu-tb" "$T/bm-sm" "$T/bm-tb" "$T/mci" "$T/mev"; cp "$V" "$T/bm-sm/" "$T/bm-tb/" 2>/dev/null || { cp "$V" "$T/bm-sm/"; cp "$V" "$T/bm-tb/"; }; cp "$V" "$T/mci/"
rc() { "$@" >/dev/null 2>&1; echo $?; }
m_lone_sm() { cp "$1" "$T/mu-sm/shard-model.py"; rc python3 -I -B "$T/mu-sm/shard-model.py" check "$F/plan" --weights "$F/mplus" --model "$root/benchmarks/shard-model.tsv"; }
m_lone_tb() { cp "$1" "$T/mu-tb/time-budget-check.py"; rc python3 -I -B "$T/mu-tb/time-budget-check.py" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$F/mplus"; }
m_bm_sm() { cp "$1" "$T/bm-sm/shard-model.py"; rc python3 -I -B "$T/bm-sm/shard-model.py" check "$F/plan" --weights "$F/mlow" --model "$root/benchmarks/shard-model.tsv"; }
m_bm_tb() { cp "$1" "$T/bm-tb/time-budget-check.py"; rc python3 -I -B "$T/bm-tb/time-budget-check.py" --budget "$root/benchmarks/time-budget.tsv" --gate-list "$F/sz" --weights "$F/mlow"; }
m_cr_py() { rc python3 -I -B "$1" "$F/mcr"; }
m_u2028_py() { rc python3 -I -B "$1" "$F/mu2028"; }
m_empty_py() { rc python3 -I -B "$1" "$F/mempty"; }
m_cr_er() { rd_shell "$1" "$F/mcr_er"; }
m_empty_awk() { local aw; aw=$(blk "$1" 'weights-awk:begin' 'weights-awk:end'); LC_ALL=C awk -v wf="$F/mempty" "$aw"$'\nBEGIN { if (wload(wf)) exit 2 }' >/dev/null 2>&1; echo $?; }
sed 's#z\.sh#scripts/tests/s01-selftest.sh#g' "$F/mcr" >"$F/mcr_er"
m_ci() { cp "$1" "$T/mci/ci-durations.py"; rc python3 -I -B "$HL" ci "$T/mci/ci-durations.py" "$F/mcr"; }
m_ev() { mkdir -p "$T/mev/benchmarks/prepush-recall" "$T/mev/scripts"; cp "$V" "$T/mev/scripts/"; cp "$1" "$T/mev/benchmarks/prepush-recall/evalsel.py"; cp "$F/mcr" "$T/evr/benchmarks/selftest-weights.tsv"; rc python3 -I -B -c "
import importlib.util, sys
sp = importlib.util.spec_from_file_location('m', sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
try: m.read_weights(sys.argv[2])
except SystemExit as e: sys.exit(2 if e.code not in (0, None) else 0)
" "$T/mev/benchmarks/prepush-recall/evalsel.py" "$T/evr"; }
m_guard() { local d="$T/gw.$RANDOM"; mkdir -p "$d/benchmarks"; cp "$F/mcr" "$d/benchmarks/selftest-weights.tsv"; sed -n '/^  if \[\[ -f benchmarks\/selftest-weights.tsv \]\]; then$/,/^  fi$/p' "$1" >"$d/snip.sh"; ( cd "$d" && rc bash snip.sh ); }
# shellcheck disable=SC2016
m_swsh() { local d="$T/sw.$RANDOM"; mkdir -p "$d"; sed -n '/^if \[\[ "\$old" != \/dev\/null \]\]; then/,/^fi$/p' "$1" >"$d/snip.sh"; ( cd "$d" && old="$F/mcr" rc bash -c 'old=$1; . ./snip.sh' x "$F/mcr" ); }
m_land() { local d="$T/ll.$RANDOM"; mkdir -p "$d"; sed -n '/^weights_invalid() {/,/^}/p;/^stale_weight() {/,/^}/p' "$1" >"$d/fn.sh"; cp "$F/mcr" "$d/w.tsv"; bash -c 'weights=$1; . "$2"; stale_weight z.sh' x "$d/w.tsv" "$d/fn.sh" 2>/dev/null; }
blk_same() { [ "$(cks "$(blk "$1" 'weights-awk:begin' 'weights-awk:end')")" = "$(cks "$AW")" ] && echo 1 || echo 0; }
mut fallbacksm "$SM" 'NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")' 'NUMBER = re.compile(r"\+?[0-9]+(\.[0-9]+)?")' m_lone_sm "2"
mut fallbacktb "$TB" 'NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")' 'NUMBER = re.compile(r"\+?[0-9]+(\.[0-9]+)?")' m_lone_tb "2"
mut bypasssm "$SM" 'loader = wv.load_weights' 'loader = lambda p: {"z.sh": 0.4}' m_bm_sm "2"
mut bypasstb "$TB" 'loader = wv.load_weights' 'loader = lambda p: {"z.sh": 1}' m_bm_tb "2"
mut crallowed "$V" 'BAD_BYTE = re.compile(rb"[^\t -~]")' 'BAD_BYTE = re.compile(rb"[^\t\r -~]")' m_cr_py "2"
mut nonasciiallowed "$V" 'BAD_BYTE = re.compile(rb"[^\t -~]")' 'BAD_BYTE = re.compile(rb"[^\t\r\x80-\xff -~]")' m_u2028_py "2"
mut emptyallowed "$V" 'if not rows:' 'if False:' m_empty_py "2"
mut awkcrallowed "$ER" 'if (l ~ /[^\t -~]/) return 2' 'if (0) return 2' m_cr_er "2"
mut awkemptyallowed "$ER" 'if (n == 0) {' 'if (0) {' m_empty_awk "2"
mut awkfloorgone "$ER" "f[2] + 0 < 1 || f[2] + 0 > 1e300" "f[2] + 0 > 1e300" rd_shell04 "2"
mut guardunrouted "$root/scripts/prepush-guard.sh" 'if (wload(wf)) { print "prepush-guard: "' 'if (0) { print "prepush-guard: "' m_guard "2"
mut guardblockdrift "$root/scripts/prepush-guard.sh" 'f[2] + 0 < 1 || f[2] + 0 > 1e300' 'f[2] + 0 < 0 || f[2] + 0 > 1e300' blk_same "1"
mut landunrouted "$root/scripts/land-lock.sh" '  if weights_invalid; then echo unknown; return; fi' '  :' m_land "unknown"
mut selftestweightsunrouted "$root/scripts/selftest-weights.sh" 'if (wload(wf)) { print "selftest-weights: "' 'if (0) { print "selftest-weights: "' m_swsh "2"
mut cidurationsbypass "$root/scripts/ci-durations.py" 'loader = wv.load_weights' 'loader = lambda p: {"z.sh": 1.0}' m_ci "2"
m_ci_lone() { mkdir -p "$T/mcil"; cp "$1" "$T/mcil/ci-durations.py"; printf 'z.sh\t+5\n' >"$F/mplus2"; rc python3 -I -B "$HL" ci "$T/mcil/ci-durations.py" "$F/mplus2"; }
mut fallbackci "$root/scripts/ci-durations.py" 'NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")' 'NUMBER = re.compile(r"\+?[0-9]+(\.[0-9]+)?")' m_ci_lone "2"
mut evalselbypass "$root/benchmarks/prepush-recall/evalsel.py" "return wv.load_weights(os.path.join(root, 'benchmarks/selftest-weights.tsv'))" 'return {"z.sh": 1.0}' m_ev "2"

# ---- prepush-registry.sh reads the weights table by the ONE rule too: a malformed row is not "a row" (new section, p380) -------------------
# A scratch root holds a copy of the REAL script, a stub suite list (one suite, x.sh) and stub counts; the weights table varies.
pr_case() { # pr_case <script> <weights file>: the exit code of the script run against that table
  local d="$T/pr.$RANDOM"; mkdir -p "$d/scripts" "$d/benchmarks"; cp "$1" "$d/scripts/prepush-registry.sh"
  printf '#!/usr/bin/env bash\necho x.sh\n' >"$d/scripts/evidence-record.sh"; printf 'import sys\nsys.exit(0)\n' >"$d/scripts/counts.py"
  cp "$2" "$d/benchmarks/selftest-weights.tsv"; : >"$d/benchmarks/suite-inputs.tsv"; : >"$d/benchmarks/mutation-baseline.md"
  bash "$d/scripts/prepush-registry.sh" >/dev/null 2>&1; echo "$?"
}
PRS=$root/scripts/prepush-registry.sh
printf 'x.sh\t3\n' >"$F/prok"; printf 'x.sh\t3\ny.sh\tabc\n' >"$F/prbad"; printf 'x.sh\tabc\n' >"$F/prbad2"; printf 'x.sh\t3\r\n' >"$F/prcr"; printf 'y.sh\t3\n' >"$F/prmiss"
check "prepush-registry: a valid table that has the suite's row passes (exit 0)" "0" "$(pr_case "$PRS" "$F/prok")"
check "prepush-registry: a malformed row elsewhere refuses the table (exit 2)" "2" "$(pr_case "$PRS" "$F/prbad")"
check "prepush-registry: the suite's own row malformed (x.sh<TAB>abc) is not a row (exit 2)" "2" "$(pr_case "$PRS" "$F/prbad2")"
check "prepush-registry: a CR row is refused (exit 2)" "2" "$(pr_case "$PRS" "$F/prcr")"
check "prepush-registry: a valid table WITHOUT the suite's row is still the MISSING finding (exit 1)" "1" "$(pr_case "$PRS" "$F/prmiss")"
m_pr() { pr_case "$1" "$F/prbad2"; }
mut prnovalidate "$PRS" 'if (wload(wf)) {' 'if (0 && wload(wf)) {' m_pr "2"

echo "selftest-weights-refresh-selftest: $OK ok, $BAD failed"
echo "gate-count: $OK"
[ "$BAD" -eq 0 ]
