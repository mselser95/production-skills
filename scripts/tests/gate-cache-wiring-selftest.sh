#!/usr/bin/env bash
# gate-cache-wiring-selftest.sh -- scripts/evidence-record.sh serves a suite from the gate cache BY DEFAULT: the suite is
# in CACHED_SUITES, GATE_CACHE is unset, empty, on, readonly or verify (unset and empty mean on), EVIDENCE_RUN_ID is
# unset or empty, CI, GITHUB_ACTIONS and EVIDENCE_IN_GATE are unset or empty (any non-empty value is CI or a gate).
# Everywhere else (GATE_CACHE=off, a run id, CI=1, a gate marker, a suite outside the table) the suite runs and a cached
# suite is reported as `cached` (never `ok`) and counted apart in the summary, followed by one hint line that appears only
# when something was served from the cache. A garbage GATE_CACHE fails the step before any suite runs. A wrapper
# refusal (exit 116/117/118/119) FAILS the step. A suite NEVER runs twice in one step: with GATE_CACHE unset or empty (the
# cache is on only by default) and no GATE_CACHE_DIR the wrapper is asked FIRST (the same arguments plus --explain, which
# runs nothing): 116 (no usable default cache LOCATION: no usable HOME / XDG_CACHE_HOME) degrades to one stderr line and ONE
# unwrapped run; 119 runs the suite wrapped, once; 117 (a broken table entry, a usage error) FAILS and the suite is not run.
# An explicit on|readonly|verify or a GATE_CACHE_DIR has no pre-flight: the wrapped run is final. Whatever a wrapped run
# returns is final, a 116 included (a suite may exit 116 itself; no stderr text is matched): the step FAILS, nothing is
# re-run. A cache directory the wrapper cannot create or fails to re-check once created is a wrapper FALLBACK (its notice
# is visible, the suite runs uncached once), never a refusal. Every degrade case also asserts that one recorder invocation
# never executes the fake suite more than once. GATE_CACHE_DIR survives the clean start so the advice works.
# The REAL CACHED_SUITES table is also proven keyable (t_real_table): `evidence-record.sh --list cached` feeds the real
# entries to `gate-run-cached.sh --explain` at the real repository root, which must answer 119, never 116/117.
# When GATE_CACHE is set explicitly to on|readonly|verify and an exclusion
# refuses it, ONE stderr line names the reason; with GATE_CACHE unset or off the refusal is silent. A recorder nested
# inside a gate (run-once.sh forces EVIDENCE_IN_GATE=1 into every gate) never serves from the cache, with GATE_CACHE unset
# in the outer environment and no run id (the plain `make evidence` shape: the marker alone must cover it), nor when the
# gate command sets GATE_CACHE itself (`env GATE_CACHE=on ...`): proven with the nesting reproducer, a modelled
# `--attest`, plain run-once and a direct EVIDENCE_IN_GATE=1. The cache itself is proven by gate-run-cached-selftest.sh;
# this proves the WIRING only. (The old opt-in-check-removed mutation is gone: the opt-in no longer exists.)
# provenance: candidate; ttl: 2027-02-27; pinning: true
# Hermetic: every case is a scratch git repo holding the REAL run-once.sh and gate-run-cached.sh, a copy of the REAL
# evidence-record.sh whose suite arrays and CACHED_SUITES table are replaced (the neighbour suite does the same), and a
# tiny fake suite that appends a line to a side-effect file. HOME and XDG_CACHE_HOME are scratch; no network; every run
# is under a hard cap with stdin from /dev/null.
# Usage: gate-cache-wiring-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch copy of evidence-record.sh (the lines carrying a `# MUT:<id>`
#                marker) and require the guarding case to go RED; the unmutated copy, placed the same way, must pass first.
# Env (TEST ONLY): WIRING_ER_SUBJECT  the evidence-record.sh under test (default ../evidence-record.sh)
#                  WIRING_ONLY        space-separated case names to run (used by --mutations)
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
SELF="$here/${BASH_SOURCE[0]##*/}"
ER_SUBJECT=${WIRING_ER_SUBJECT:-$root/scripts/evidence-record.sh}
WRAPPER=$root/scripts/gate-run-cached.sh
[ -r "$ER_SUBJECT" ] && [ -r "$WRAPPER" ] && [ -r "$root/scripts/run-once.sh" ] || { echo "wiring: subject scripts missing" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE EVIDENCE_MAX_AGE EVIDENCE_CLEAN_ENV MAKEFLAGS MFLAGS CI GITHUB_ACTIONS \
  GATE_CACHE GATE_CACHE_DIR GATE_CACHE_LOG GATE_CACHE_EPOCH XDG_CACHE_HOME \
  GATE_CACHE_TEST_FORMAT GATE_CACHE_TEST_BASHV GATE_CACHE_TEST_UNAME GATE_CACHE_TEST_TODAY

# The scratch root must be OUTSIDE the repository: the wrapper refuses a cache directory inside the work tree it keys (cache directory refused), and the
# pool gives every suite a private TMPDIR under the recorder's own TMPDIR, so a recorder started with TMPDIR inside the checkout (a local run) made the
# real-table case fail while the suite passes alone. CI's TMPDIR is outside the checkout, which is the only reason it never showed there.
# The base is CANONICAL (pwd -P: no trailing slash, no symlink): macOS TMPDIR ends with `/`, and "$TMPDIR/x" then holds `//`, which the wrapper refuses.
{ b_abs=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P); } || b_abs=""
base=${b_abs:-/tmp}
root_p=$(cd "$root" && pwd -P)
case "$base/" in "$root_p"/*|"$root"/*) base=/tmp ;; esac
case $base in /*) ;; *) base=/tmp ;; esac
base=$(cd "$base" && pwd -P)
T=$(mktemp -d "$base/gate-cache-wiring.XXXXXX") || exit 2
PROBE_D=""
cleanup() { case $T in */gate-cache-wiring.*) rm -rf -- "$T" ;; esac; case $PROBE_D in */.evidence/wiring-tmpdir-probe.*) rm -rf -- "$PROBE_D" ;; esac; }
trap cleanup EXIT
mkdir -p "$T/home" "$T/tmp"; export HOME="$T/home" TMPDIR="$T/tmp"

TAB=$'\t'
CASES=0; FAILED=0; SKIPS=()
skip() { SKIPS+=("$1 ($2)"); printf '  skip %s (%s)\n' "$1" "$2"; } # a skipped case is NOT an ok: it is counted apart and named at the end
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-72s %s\n' "$1" "$3"
  else printf '  FAIL %-72s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1))
    [ -s "${C:-/nonexistent}/err" ] && { echo "       stderr of the last run:"; head -n 6 "$C/err" | cut -c1-200 | sed 's/^/         /'; }; fi; }
capped() { perl -e 'alarm shift; exec @ARGV' "$@"; }

SUITE=scripts/tests/fake-selftest.sh
GOOD_TABLE="  \"$SUITE|$SUITE scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh\""

# mkrec DEST TABLE: the evidence-record.sh under test with the suite list replaced by the fake suites and the
# CACHED_SUITES body replaced by TABLE (everything else is the real code)
mkrec() {
  TBL=$2 GONE=${3:-} awk '
    /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ {
      match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH)
      if (n == "GATES" && ENVIRON["GONE"] == "") { print; next }
      print n "=("
      if (n == "GATES") print "  \"" ENVIRON["GONE"] "\""
      if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"'"
      if (n == "CACHED_SUITES" && ENVIRON["TBL"] != "") print ENVIRON["TBL"]
      print ")"; skip = 1; next }
    skip { if ($0 ~ /^\)/) skip = 0; next }
    { print }' "$ER_SUBJECT" > "$1"
}
# newcase NAME TABLE: C R, a committed scratch repo; the side-effect file is $C/count, the suite's exit code $C/rc
newcase() {
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac # a case listed twice (the mutation control) starts from nothing
  mkdir -p "$R/scripts/tests" "$C/xdg"; : > "$C/count"
  export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"
  cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  mkrec "$R/scripts/evidence-record.sh" "$2" "${3:-}"
  if [ -n "${3:-}" ]; then printf 'selftests:\n\tbash scripts/evidence-record.sh --run selftests\n' > "$R/Makefile"; fi
  printf '#!/usr/bin/env bash\necho x >> "%s"\nrc=0; [ -f "%s" ] && read -r rc < "%s"\necho "2 ok, 0 failed"\nexit "$rc"\n' "$C/count" "$C/rc" "$C/rc" > "$R/$SUITE"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
# er [VAR=value ...]: the recorder in the case repo, no run id unless given; RC, OUT
er() {
  local b; b=$(cnt)
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID ZZ_DIRTY=1 "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?; OUT=$(<"$C/out"); DELTA=$(( $(cnt) - b ))
}
# inv: the invariant of every degrade case: one recorder invocation never executes the fake suite more than once
inv() { check "invariant: that invocation executed the suite at most once (delta $DELTA)" yes "$([ "$DELTA" -le 1 ] && echo yes || echo no)"; }
cnt() { local n=0 l; while IFS= read -r l; do n=$((n + 1)); done < "$C/count"; echo "$n"; }
suiteline() { local want; printf -v want '  %-52s %s' fake-selftest.sh "$1"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
has() { if [[ "$1" == *"$2"* ]]; then echo yes; else echo no; fi; }
entries() { find "$C/xdg" -type f \( -name '[0-9a-f]*' -o -name '.entry.*' \) 2>/dev/null | wc -l | tr -d ' '; } # ENTRY files only (the log and the cache directory are not entries)

HINT='selftests: 1 served from the cache -- GATE_CACHE=off make selftests runs them'
errlines() { local n=0 l; while IFS= read -r l; do case $l in 'gate-cache: not used: '*) n=$((n + 1)) ;; esac; done < "$C/err"; echo "$n"; }
t_default() {
  newcase default "$GOOD_TABLE"
  er
  check "default (GATE_CACHE unset), first run: executes, ok, a store, old summary, NO hint line" "0 1 yes yes no" "$RC $(cnt) $(suiteline ok) $(has "$OUT" 'selftests: 1 passed') $(has "$OUT" 'served from the cache')"
  er
  check "default (GATE_CACHE unset), second run: served as cached, the suite did not run again" "0 1 yes" "$RC $(cnt) $(suiteline cached)"
  check "default: summary counts cached apart and the hint line follows it" "yes yes" "$(has "$OUT" 'selftests: 0 ok, 1 cached, 0 failed') $(has "$OUT" "$HINT")"
  check "default: the hint is ONE line, on stdout, after the summary" "1 yes" "$(grep -c 'GATE_CACHE=off make selftests' "$C/out") $(has "$OUT" "0 failed
$HINT")"
  check "default: nothing on stderr" 0 "$(wc -c < "$C/err" | tr -d ' ')"
}
t_off() {
  newcase off "$GOOD_TABLE"
  er GATE_CACHE=off; er GATE_CACHE=off
  check "GATE_CACHE=off: executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  check "GATE_CACHE=off: no cache artefact, no hint, old summary, silent stderr" "0 no yes 0" "$(entries) $(has "$OUT" 'served from the cache') $(has "$OUT" 'selftests: 1 passed') $(wc -c < "$C/err" | tr -d ' ')"
  er GATE_CACHE=on; er GATE_CACHE=off
  check "a warm entry exists, GATE_CACHE=off: executed anyway, never served" "4 yes" "$(cnt) $(suiteline ok)"
}
t_empty() {
  newcase empty "$GOOD_TABLE"
  er GATE_CACHE=; er GATE_CACHE=
  check "GATE_CACHE empty (same as unset): the second run is cached, the suite ran once" "1 yes" "$(cnt) $(suiteline cached)"
  check "GATE_CACHE empty: the hint line is printed" yes "$(has "$OUT" "$HINT")"
}
t_garbage() {
  newcase garbage "$GOOD_TABLE"
  er GATE_CACHE=garbage
  check "GATE_CACHE=garbage: the step FAILS (exit 2), the suite did not run" "2 0" "$RC $(cnt)"
  check "GATE_CACHE=garbage: the message names the accepted values" "yes yes yes" "$(has "$(<"$C/err")" 'on, readonly, verify') $(has "$(<"$C/err")" 'off') $(has "$(<"$C/err")" 'garbage')"
  check "GATE_CACHE=garbage: no per-suite line, no cache artefact" "no 0" "$(has "$OUT" 'fake-selftest.sh') $(entries)"
}
t_ci_value() {
  newcase civalue "$GOOD_TABLE"
  er GATE_CACHE=on CI=1; er GATE_CACHE=on CI=1
  check "CI=1 (not true) with GATE_CACHE=on: executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on GITHUB_ACTIONS=1
  check "GITHUB_ACTIONS=1 with GATE_CACHE=on: executed again, never cached" "3 yes" "$(cnt) $(suiteline ok)"
  check "CI=1: no cache artefact was created" 0 "$(entries)"
  er CI=1; er CI=1
  check "CI=1 with GATE_CACHE UNSET: executed twice more, never cached, no cache artefact" "5 yes 0" "$(cnt) $(suiteline ok) $(entries)"
}
t_readonly() {
  newcase readonly "$GOOD_TABLE"
  er GATE_CACHE=readonly
  check "readonly, a miss: executes, reported ok" "0 1 yes" "$RC $(cnt) $(suiteline ok)"
  check "readonly, a miss: nothing was stored" 0 "$(entries)"
  er GATE_CACHE=on
  check "on: a store (the suite ran once more)" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=readonly
  check "readonly, a prior entry: served as cached, the suite did not run" "2 yes" "$(cnt) $(suiteline cached)"
  printf '# edited\n' >> "$R/$SUITE"; er GATE_CACHE=readonly
  check "readonly, inputs changed: executes (ok)" "3 yes" "$(cnt) $(suiteline ok)"
}
t_nesting() {
  # the reproducer: a recorder nested inside a recorded gate, the opt-in exported in the OUTER environment
  newcase nesting "$GOOD_TABLE"
  local outer=(bash scripts/run-once.sh probe-selftests -- bash scripts/evidence-record.sh --run selftests) rc1 rc2 res n=0 l
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID GATE_CACHE=on "${outer[@]}" ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?; OUT=$(<"$C/out")
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID GATE_CACHE=on "${outer[@]}" ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?; OUT=$(<"$C/out")
  check "nested, no run id, GATE_CACHE=on in the outer env: exit 0 twice" "0 0" "$rc1 $rc2"
  check "nested: the inner suite executed BOTH times (side-effect file)" 2 "$(cnt)"
  check "nested: never printed cached, no HIT line" "no no" "$(has "$OUT" 'cached') $(has "$OUT" 'gate-cache')"
  check "nested: no cache artefact was created" 0 "$(entries)"
  : > "$C/count"
  ( cd "$R" && capped 60 env EVIDENCE_RUN_ID=n1 EVIDENCE_RESULTS="$C/res.tsv" GATE_CACHE=on "${outer[@]}" ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?; OUT=$(<"$C/out")
  res=$(<"$C/res.tsv")
  while IFS= read -r l; do case $l in v3"$TAB"probe-selftests"$TAB"*"$TAB"0"$TAB"*) n=$((n + 1)) ;; esac; done <<<"$res"
  check "nested, with a run id: exit 0, one honest executed line for the outer gate, the suite ran" "0 1 1" "$rc1 $n $(cnt)"
  check "nested, with a run id: never cached" no "$(has "$OUT" 'cached')"
}
t_nesting_unset() {
  # the same reproducer with GATE_CACHE UNSET in the outer environment (the default is now on): only the marker covers it
  newcase nestingunset "$GOOD_TABLE"
  local outer=(bash scripts/run-once.sh probe-selftests -- bash scripts/evidence-record.sh --run selftests) rc1 rc2
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE "${outer[@]}" ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE "${outer[@]}" ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?; OUT=$(<"$C/out")
  check "nested, GATE_CACHE unset, no run id: exit 0 twice, the inner suite executed BOTH times" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "nested, GATE_CACHE unset: never cached, no hint, no cache artefact, silent stderr" "no no 0 0" "$(has "$OUT" 'cached') $(has "$OUT" 'gate-cache') $(entries) $(wc -c < "$C/err" | tr -d ' ')"
}
t_attest() {
  # a modelled `make evidence`: --attest, no run id, a scratch GATES holding only probe-selftests (a make target that
  # runs `--run selftests`), GATE_CACHE=on in the outer environment
  newcase attest "$GOOD_TABLE" "probe-selftests|make --no-print-directory selftests"
  local rc1 rc2 j
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID GATE_CACHE=on bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID GATE_CACHE=on bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out"); j=""
  local f; for f in "$R"/.prod/evidence/*.json; do [ -f "$f" ] && j=$(<"$f"); done
  check "attest x2: exit 0 twice, the suite really ran both times (side-effect file)" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "attest: the record says source executed, totals executed 1 / attested 0" "yes yes yes" "$(has "$j" '"source": "executed"') $(has "$j" '"executed": 1') $(has "$j" '"attested": 0')"
  check "attest: nothing cached in the record or the output" "no no" "$(has "$j" 'cached') $(has "$OUT" 'cached')"
}
t_ingate_attest() {
  # THE PLAIN `make evidence` SHAPE (the case the old opt-in used to cover; the marker alone must cover it now): GATES
  # entry `probe-selftests|make --no-print-directory selftests`, --attest twice, no run id, GATE_CACHE UNSET everywhere
  newcase ingateattest "$GOOD_TABLE" "probe-selftests|make --no-print-directory selftests"
  local rc1 rc2 j1="" j2="" f
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  for f in "$R"/.prod/evidence/*.json; do [ -f "$f" ] && j1=$(<"$f"); done
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out")
  for f in "$R"/.prod/evidence/*.json; do [ -f "$f" ] && j2=$(<"$f"); done
  printf '  note plain make evidence shape: exit %s %s, suite ran %s times, JSON source executed: %s %s\n' "$rc1" "$rc2" "$(cnt)" "$(has "$j1" '"source": "executed"')" "$(has "$j2" '"source": "executed"')"
  check "plain make evidence shape (GATE_CACHE unset), attest x2: exit 0 twice, the suite ran BOTH times" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "plain make evidence shape: the record says executed both times, nothing cached anywhere" "yes yes no no no" "$(has "$j1" '"source": "executed"') $(has "$j2" '"source": "executed"') $(has "$j1$j2" 'cached') $(has "$OUT" 'cached') $(has "$OUT" 'gate-cache')"
  check "plain make evidence shape: no cache artefact was created, silent stderr" "0 0" "$(entries) $(wc -c < "$C/err" | tr -d ' ')"
}
t_ingate_attest_env() {
  # the reviewer's reproducer: a recorded gate command that ITSELF sets GATE_CACHE, two --attest runs, no run id anywhere
  newcase ingateattestenv "$GOOD_TABLE" "probe-selftests|env GATE_CACHE=on make --no-print-directory selftests"
  local rc1 rc2 j1="" j2="" f
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  for f in "$R"/.prod/evidence/*.json; do [ -f "$f" ] && j1=$(<"$f"); done
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/evidence-record.sh --attest ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out")
  for f in "$R"/.prod/evidence/*.json; do [ -f "$f" ] && j2=$(<"$f"); done
  check "gate sets GATE_CACHE itself, attest x2: exit 0 twice, the suite ran BOTH times" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "gate sets GATE_CACHE itself: the record says executed both times, nothing cached anywhere" "yes yes no no no" "$(has "$j1" '"source": "executed"') $(has "$j2" '"source": "executed"') $(has "$j1$j2" 'cached') $(has "$OUT" 'cached') $(has "$OUT" 'gate-cache')"
  check "gate sets GATE_CACHE itself: no cache artefact was created" 0 "$(entries)"
}
t_ingate_runonce() {
  # the same through plain run-once.sh (no GATES entry), GATE_CACHE unset, then set by the gate command; no run id
  newcase ingaterunonce "$GOOD_TABLE"
  local rc1 rc2
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE bash scripts/run-once.sh x -- bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID -u GATE_CACHE bash scripts/run-once.sh x -- bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out")
  check "run-once x -- recorder, GATE_CACHE unset, no run id: exit 0 twice, the suite ran both times" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "run-once x -- recorder, GATE_CACHE unset: never cached, no HIT line, no cache artefact" "no no 0" "$(has "$OUT" 'cached') $(has "$OUT" 'gate-cache') $(entries)"
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/run-once.sh x -- env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/run-once.sh x -- env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out")
  check "run-once x -- env GATE_CACHE=on recorder, no run id: exit 0 twice, the suite ran both times more" "0 0 4" "$rc1 $rc2 $(cnt)"
  check "run-once x -- env GATE_CACHE=on recorder: never cached, no cache artefact" "no 0" "$(has "$OUT" 'cached') $(entries)"
}
t_ingate_direct() {
  # the marker alone, set by the caller of the recorder: the cache is never used, even with a warm entry
  newcase ingatedirect "$GOOD_TABLE"
  er EVIDENCE_IN_GATE=1; er EVIDENCE_IN_GATE=1
  check "EVIDENCE_IN_GATE=1 with GATE_CACHE unset: executed twice, never cached" "2 yes 0" "$(cnt) $(suiteline ok) $(entries)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=1; er GATE_CACHE=on EVIDENCE_IN_GATE=1
  check "EVIDENCE_IN_GATE=1 with GATE_CACHE=on: executed twice more, never cached" "4 yes 0" "$(cnt) $(suiteline ok) $(entries)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=0
  check "EVIDENCE_IN_GATE=0 (any non-empty value is a gate): executed again, never cached" "5 yes 0" "$(cnt) $(suiteline ok) $(entries)"
  # the positive control, in the same repo: without the marker the default IS served, and a warm entry is not served to a gate
  er; er
  check "no marker, GATE_CACHE unset: the first run stores (executes), the second is served as cached" "6 yes" "$(cnt) $(suiteline cached)"
  er EVIDENCE_IN_GATE=1
  check "a warm entry exists, EVIDENCE_IN_GATE=1: executed, not served" "7 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=
  check "EVIDENCE_IN_GATE empty counts as unset (served from the warm entry)" "7 yes" "$(cnt) $(suiteline cached)"
}
t_reason() {
  # the stderr reason line: ONLY when GATE_CACHE is explicitly on|readonly|verify and an exclusion refuses it
  newcase reason "$GOOD_TABLE"
  er GATE_CACHE=on EVIDENCE_IN_GATE=1
  check "explicit on + gate marker: ONE stderr line naming the gate" "1 yes" "$(errlines) $(has "$(<"$C/err")" 'gate-cache: not used: running inside a recorded gate')"
  er GATE_CACHE=readonly EVIDENCE_IN_GATE=1
  check "explicit readonly + gate marker: ONE stderr line" 1 "$(errlines)"
  er GATE_CACHE=verify CI=1
  check "explicit verify + CI: ONE stderr line naming CI" "1 yes" "$(errlines) $(has "$(<"$C/err")" 'gate-cache: not used: CI or GITHUB_ACTIONS is set')"
  er GATE_CACHE=on GITHUB_ACTIONS=true
  check "explicit on + GITHUB_ACTIONS: ONE stderr line naming CI" "1 yes" "$(errlines) $(has "$(<"$C/err")" 'CI or GITHUB_ACTIONS is set')"
  er GATE_CACHE=on EVIDENCE_RUN_ID=r9 EVIDENCE_RESULTS="$C/res.tsv"
  check "explicit on + run id: ONE stderr line naming the run id" "1 yes" "$(errlines) $(has "$(<"$C/err")" 'gate-cache: not used: EVIDENCE_RUN_ID is set')"
  local a e1
  er EVIDENCE_IN_GATE=1; a=$(errlines)
  er CI=1; a="$a $(errlines)"
  er EVIDENCE_RUN_ID=r9 EVIDENCE_RESULTS="$C/res.tsv"; a="$a $(errlines)"
  er GATE_CACHE= EVIDENCE_IN_GATE=1; a="$a $(errlines)"
  check "GATE_CACHE unset or empty + gate marker / CI / run id: the refusal is SILENT" "0 0 0 0" "$a"
  er GATE_CACHE=off EVIDENCE_IN_GATE=1; a=$(errlines)
  er GATE_CACHE=off CI=1; a="$a $(errlines)"
  check "GATE_CACHE=off + an exclusion: silent (the user already turned it off)" "0 0" "$a"
  er GATE_CACHE=on; e1=$(errlines); er GATE_CACHE=on; a="$e1 $(errlines) $(suiteline cached)"
  check "explicit on, nothing refuses it (a store, then a hit): no reason line" "0 0 yes" "$a"
}
t_cached() {
  newcase cached "$GOOD_TABLE"
  er GATE_CACHE=on; check "first run executes: exit 0, per-suite line ok" "0 yes" "$RC $(suiteline ok)"
  check "first run: the suite ran once, summary is the old one" "1 yes" "$(cnt) $(has "$OUT" 'selftests: 1 passed')"
  er GATE_CACHE=on; check "second run (opted in, no run id, not CI): per-suite line says cached, exit 0" "0 yes" "$RC $(suiteline cached)"
  check "second run: the suite did NOT run again (side-effect file)" 1 "$(cnt)"
  check "second run: the HIT line is shown, summary counts cached apart" "yes yes no" "$(has "$OUT" 'gate-cache: HIT ') $(has "$OUT" 'selftests: 0 ok, 1 cached, 0 failed') $(has "$OUT" 'selftests: 1 passed')"
  check "second run: never printed as ok" no "$(suiteline ok)"
}
t_input_change() {
  newcase inputchange "$GOOD_TABLE"
  er GATE_CACHE=on; er GATE_CACHE=on; check "warm: two runs, one execution" 1 "$(cnt)"
  printf '# edited\n' >> "$R/$SUITE"
  er GATE_CACHE=on; check "an input changed: the suite executes again, per-suite ok" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on; check "unchanged again: cached" "2 yes" "$(cnt) $(suiteline cached)"
}
t_run_id() {
  newcase runid "$GOOD_TABLE"
  er GATE_CACHE=on EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/res.tsv"; check "run id set: first run ok" "0 yes" "$RC $(suiteline ok)"
  er GATE_CACHE=on EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/res.tsv"; check "run id set: second run ok too, never cached" "0 yes no" "$RC $(suiteline ok) $(has "$OUT" 'gate-cache')"
  check "run id set: the suite ran twice (side-effect file)" 2 "$(cnt)"
  local res n=0 l; res=$(<"$C/res.tsv")
  while IFS= read -r l; do case $l in v3*"selftest:$SUITE"*) n=$((n + 1)) ;; esac; done <<<"$res"
  check "run id set: the results file has one executed line per run" 2 "$n"
  check "run id set: no cache artefact was created" 0 "$(entries)"
  er GATE_CACHE=on EVIDENCE_RUN_ID=; er GATE_CACHE=on EVIDENCE_RUN_ID=
  check "an EMPTY run id counts as unset (the cache is used)" "3 yes" "$(cnt) $(suiteline cached)"
  newcase runidunset "$GOOD_TABLE"
  er EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/res.tsv"; er EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/res.tsv"
  check "run id set, GATE_CACHE UNSET: executed twice, never cached, no cache artefact" "2 yes 0" "$(cnt) $(suiteline ok) $(entries)"
}
t_ci() {
  newcase ci "$GOOD_TABLE"
  er GATE_CACHE=on CI=true; er GATE_CACHE=on CI=true
  check "CI=true: executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on GITHUB_ACTIONS=true
  check "GITHUB_ACTIONS=true: executed again, never cached" "3 yes" "$(cnt) $(suiteline ok)"
  check "CI: no cache artefact was created" 0 "$(entries)"
  er CI=true; er GITHUB_ACTIONS=true
  check "CI=true / GITHUB_ACTIONS=true with GATE_CACHE UNSET: executed, never cached, no cache artefact" "5 yes 0" "$(cnt) $(suiteline ok) $(entries)"
}
t_verify() {
  newcase verify "$GOOD_TABLE"
  er GATE_CACHE=verify; er GATE_CACHE=verify
  check "GATE_CACHE=verify reaches the wrapper: the second run re-executes, reported ok" "2 yes" "$(cnt) $(suiteline ok)"
}
t_not_in_table() {
  # a stub `bash` first on PATH records the argv of every `bash ...` call, then runs the real one
  newcase notable "$GOOD_TABLE"
  rm -f "$R/$SUITE"; printf '#!/usr/bin/env bash\necho x >> "%s"\necho "2 ok, 0 failed"\nexit 0\n' "$C/count" > "$R/scripts/tests/other-selftest.sh"
  mkdir -p "$C/stubbin"
  printf '#!/bin/sh\nfor a in "$@"; do printf "%%s|" "$a"; done >> "%s"\necho >> "%s"\nexec "%s" "$@"\n' "$C/argv" "$C/argv" "$BASH" > "$C/stubbin/bash"
  chmod +x "$C/stubbin/bash"
  ( cd "$R" && git add -A && git commit -qm other ) >/dev/null 2>&1
  er GATE_CACHE=on "PATH=$C/stubbin:$PATH"
  local argv="" want="scripts/run-once.sh|--quiet|--count|selftest:scripts/tests/other-selftest.sh|--|bash|scripts/tests/other-selftest.sh|"
  [ -f "$C/argv" ] && argv=$(<"$C/argv")
  check "a suite outside the table: run-once is called with the pre-cache command line" "yes" "$(has "
$argv
" "
$want
")"
  check "a suite outside the table: the wrapper is never called; it ran once; old summary" "no 1 yes" "$(has "$argv" 'gate-run-cached.sh') $(cnt) $(has "$OUT" 'selftests: 1 passed')"
}
t_refused() {
  newcase refused "  \"$SUITE|$SUITE scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh scripts/no-such-input.sh\""
  er GATE_CACHE=on
  check "wrapper refusal (117): the selftests step FAILS" "1 yes no no" "$RC $(suiteline FAIL) $(suiteline ok) $(suiteline cached)"
  check "wrapper refusal: says the wrapper refused or the suite itself exited; nothing ran" "yes 0" "$(has "$OUT" 'the wrapper refused or the suite itself exited 117') $(cnt)"
}
t_failing() {
  newcase failing "$GOOD_TABLE"
  echo 1 > "$C/rc"
  er GATE_CACHE=on; local r1=$RC; er GATE_CACHE=on
  check "a failing suite: fails twice" "1 1 yes" "$r1 $RC $(suiteline FAIL)"
  check "a failing suite is never cached: executed twice" 2 "$(cnt)"
  echo 0 > "$C/rc"; er GATE_CACHE=on
  check "fixed: executes (never served from the failure) and passes" "3 0 yes" "$(cnt) $RC $(suiteline ok)"
}
# erx [env-args...]: like er, but the args go to `env` BEFORE the assignment, so `-u HOME` works
erx() {
  local b; b=$(cnt)
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID "$@" ZZ_DIRTY=1 bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?; OUT=$(<"$C/out"); DELTA=$(( $(cnt) - b ))
}
t_degrade() {
  # the reviewer's reproducer: cache on only by default, no usable cache location: the step PASSES, uncached
  newcase degrade "$GOOD_TABLE"
  erx -u HOME -u XDG_CACHE_HOME; inv
  check "default + HOME unset, no XDG: the step PASSES, the suite ran once, ok (not cached), old summary" "0 1 yes yes" "$RC $(cnt) $(suiteline ok) $(has "$OUT" 'selftests: 1 passed')"
  check "default + HOME unset: ONE stderr line, it carries the wrapper's reason and says uncached; nothing stored" "1 yes yes yes 0" "$(errlines) $(has "$(<"$C/err")" 'gate-cache: not used: gate-run-cached: no absolute XDG_CACHE_HOME or HOME') $(has "$(<"$C/err")" '; running the suite uncached') $(has "$OUT" 'selftests: 1 passed') $(entries)"
  erx -u XDG_CACHE_HOME HOME=relative; inv
  check "default + HOME=relative: PASSES, the suite ran again (2), ok, ONE stderr line, summary 1 passed" "0 2 yes 1 yes" "$RC $(cnt) $(suiteline ok) $(errlines) $(has "$OUT" 'selftests: 1 passed')"
}
t_degrade_explicit() {
  newcase degradeexplicit "$GOOD_TABLE"
  erx -u HOME -u XDG_CACHE_HOME GATE_CACHE=on; inv
  check "explicit on + HOME unset: the step FAILS (fail closed), the suite did not run" "1 0 yes" "$RC $(cnt) $(suiteline FAIL)"
  erx -u HOME -u XDG_CACHE_HOME GATE_CACHE=readonly
  check "explicit readonly + HOME unset: the step FAILS, the suite did not run" "1 0" "$RC $(cnt)"
  check "explicit on/readonly + 116: the wrapper's message is on stderr and the failure names code 116" "yes yes" "$(has "$(<"$C/err")" 'gate-run-cached: no absolute XDG_CACHE_HOME or HOME') $(has "$OUT" 'exit 116')"
}
t_typo() {
  # the reviewer's reproducer: a broken CACHED_SUITES entry (an input that matches nothing) in DEFAULT mode. It used to pass
  # (rc 0, `selftests: 1 passed`, one stderr line) and the cache silently never worked again; it is a 117 now and the step FAILS
  newcase typo "  \"$SUITE|$SUITE scripts/typo.sh\""
  er; inv
  check "default + a table input that matches nothing: the step FAILS, the suite did not run, no ok line" "1 0 yes no" "$RC $(cnt) $(suiteline FAIL) $(suiteline ok)"
  check "default + typo: stderr carries the wrapper's reason naming the input; NOT degraded to an uncached run" "yes yes no 0" "$(has "$(<"$C/err")" 'inputs matched nothing') $(has "$(<"$C/err")" 'scripts/typo.sh') $(has "$(<"$C/err")$OUT" 'uncached') $(entries)"
  check "default + typo: the step says 117 and is never the old '1 passed'" "yes no" "$(has "$OUT" 'exit 117') $(has "$OUT" 'selftests: 1 passed')"
}
t_real_table() {
  # NOT a scratch table: the REAL CACHED_SUITES of the recorder under test, at the real repository root (read-only use), is fed
  # to the wrapper's --explain. The entries come from `evidence-record.sh --list cached` (the recorder's own table and its own
  # argument builder), never from a regex over its text.
  local e="$T/realtable" out lrc suite args n=0 nmiss=0 bad="" rc av=() noprobe=0
  # The key probes `<tool> --version` for the tools the table's rows declare (env, seq, mv ...): BSD tools (macOS) have no --version, the wrapper then refuses (117),
  # which is the KEY doing its job, not a defect of the table. The Linux key is not weakened for that: this check is declared Linux-only, visibly.
  env --version >/dev/null 2>&1 || noprobe=1
  rm -rf "$e"; mkdir -p "$e/home" "$e/xdg"
  out=$(cd "$root" && capped 30 bash "$ER_SUBJECT" --list cached </dev/null 2>"$e/lerr"); lrc=$?
  check "real table: evidence-record.sh --list cached exits 0" 0 "$lrc"
  # The entries are independent and each --explain is ~1-3 s of key computation (git ls-files + hashing the inputs): 28 of them
  # serially were ~90 s idle on a loaded host. They run in a POOL of 4 (each writes its own rc/err files under $e/r.<n>), then
  # the verdict is read back in table order, so every entry is still checked and reported exactly as before.
  local -a suites=() argsl=()
  while IFS="$TAB" read -r suite args; do
    [ -n "$suite" ] || continue
    suites+=("$suite"); argsl+=("$args")
  done <<<"$out"
  n=${#suites[@]}
  # static striping like run_cases (no `wait -n`, no polling): worker w takes entries w, w+4, ...
  local i w p jobs=4; local -a pids=()
  for ((w = 0; w < jobs; w++)); do
    (
      for ((i = w; i < n; i += jobs)); do
        read -ra av <<<"${argsl[$i]}"
        ( cd "$root" && capped 60 env HOME="$e/home" XDG_CACHE_HOME="$e/xdg" bash "$WRAPPER" --explain ${av[@]+"${av[@]}"} ) </dev/null >"$e/r.$i.out" 2>"$e/r.$i.err"
        echo $? >"$e/r.$i.rc"
      done
    ) </dev/null &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p"; done
  for ((i = 0; i < n; i++)); do
    suite=${suites[$i]}
    [ -f "$root/$suite" ] || { nmiss=$((nmiss + 1)); printf '  note real table: suite %s does not exist\n' "$suite"; }
    rc=$(cat "$e/r.$i.rc" 2>/dev/null || echo missing)
    printf '  note real table: %s -> --explain exit %s: %s\n' "$suite" "$rc" "$(head -n 1 "$e/r.$i.err" | cut -c1-160)"
    [ "$rc" = 119 ] || bad="$bad $suite=$rc"
  done
  check "real table: at least one entry was listed (the check is not vacuous)" yes "$([ "$n" -gt 0 ] && echo yes || echo no)"
  check "real table: every suite named in the table exists" 0 "$nmiss"
  if [ "$noprobe" = 1 ]; then skip "real table: --explain on every real entry exits 119" "this host's env has no --version (BSD): the tool-version key cannot be probed, Linux only"
  else check "real table: gate-run-cached.sh --explain on every real entry exits 119 (keyable, nothing run), never 116/117" "" "${bad# }"; fi
}
t_degrade_dir() {
  # the advice in the wrapper's message works: GATE_CACHE_DIR must survive the recorder's clean start
  newcase degradedir "$GOOD_TABLE"
  mkdir -p "$C/cdir"
  erx -u HOME -u XDG_CACHE_HOME "GATE_CACHE_DIR=$C/cdir"; local r1=$RC
  erx -u HOME -u XDG_CACHE_HOME "GATE_CACHE_DIR=$C/cdir"; inv
  check "default + HOME unset + GATE_CACHE_DIR=<abs dir>: the second run is served as cached, the suite ran once" "0 0 1 yes" "$r1 $RC $(cnt) $(suiteline cached)"
}
t_degrade_116() {
  # a suite that ITSELF exits 116 is not the wrapper's refusal, even when it prints a `gate-run-cached: ` line: --explain says
  # the location is usable, so in default mode the step FAILS at once with the suite's own 116, run once
  newcase degrade116 "$GOOD_TABLE"
  printf '#!/usr/bin/env bash\necho x >> "%s"\necho "gate-run-cached: pretend location refusal" >&2\nexit 116\n' "$C/count" > "$R/$SUITE"
  er; inv
  check "default + a suite that prints a wrapper-looking line and exits 116: the step FAILS at once, the suite ran once, never degraded" "1 1 yes" "$RC $(cnt) $(suiteline FAIL)"
  printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 116\n' "$C/count" > "$R/$SUITE"
  er; inv
  check "default + a suite that exits 116 with no wrapper line: the step FAILS at once, the suite ran once more (2)" "1 2 yes" "$RC $(cnt) $(suiteline FAIL)"
}
t_degrade_ask() {
  # the default cache location cannot be CREATED (XDG_CACHE_HOME = a mode-500 directory): the pre-flight --explain answers 119
  # (nothing is created by it), the wrapper prints its "not caching this run" notice and runs the suite uncached, and the suite
  # itself exits 116. Whatever a wrapped run returns is final: the step FAILS and the suite is NOT re-run.
  if [ "$(id -u)" = 0 ]; then
    printf '  skip degrade_ask: running as root, mode 500 is not enforced, the unwritable cache location cannot be built\n'
    return 0
  fi
  newcase degradeask "$GOOD_TABLE"
  mkdir "$C/ro"; chmod 500 "$C/ro"
  printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 116\n' "$C/count" > "$R/$SUITE"
  erx -u HOME XDG_CACHE_HOME="$C/ro"; inv
  check "default + unwritable XDG_CACHE_HOME + a suite that always exits 116: the step FAILS, the suite ran exactly ONCE" "1 1 yes" "$RC $(cnt) $(suiteline FAIL)"
  check "default + a suite that exits 116: the wrapper's fallback notice is visible, no recorder uncached line, summary absent" "yes no no" "$(has "$(<"$C/err")" 'not caching this run') $(has "$(<"$C/err")" 'running the suite uncached') $(has "$OUT" 'selftests: 1 passed')"
  # the hidden-failure case: 116 the first time, 0 the second: a re-run would turn a failure into a pass
  : > "$C/count"
  printf '#!/usr/bin/env bash\necho x >> "%s"\nn=0; while IFS= read -r _; do n=$((n + 1)); done < "%s"\n[ "$n" -eq 1 ] && exit 116\necho "2 ok, 0 failed"\nexit 0\n' "$C/count" "$C/count" > "$R/$SUITE"
  erx -u HOME XDG_CACHE_HOME="$C/ro"; inv
  check "default + unwritable XDG_CACHE_HOME + a suite that exits 116 once then 0: the step FAILS, the suite ran exactly ONCE" "1 1 yes no" "$RC $(cnt) $(suiteline FAIL) $(has "$OUT" 'selftests: 1 passed')"
  chmod 700 "$C/ro"
}
t_degrade_shim() {
  # the reviewer's hidden-failure path: the wrapper creates its cache directory and its re-check of the FRESH directory fails
  # (modelled by a PATH `mkdir` shim that makes it group-writable): the wrapper does not refuse, it falls back and RUNS the
  # suite. A recorder that asked AFTER the run would find the directory existing, degrade and run the suite a second time.
  # Here: pre-flight 119 (nothing exists yet), one wrapped run, final. Needs no unwritable directory, so it also runs as root.
  newcase degradeshim "$GOOD_TABLE"
  mkdir "$C/shim"
  printf '#!/bin/bash\n%s "$@"; rc=$?\nfor a in "$@"; do case $a in */gate-run-cached/*) [ -d "$a" ] && chmod 770 "$a" ;; esac; done\nexit "$rc"\n' "$(command -v mkdir)" > "$C/shim/mkdir"
  chmod 755 "$C/shim/mkdir"
  printf '#!/usr/bin/env bash\necho x >> "%s"\nn=0; while IFS= read -r _; do n=$((n + 1)); done < "%s"\n[ "$n" -eq 1 ] && exit 116\necho "2 ok, 0 failed"\nexit 0\n' "$C/count" "$C/count" > "$R/$SUITE"
  erx "PATH=$C/shim:$PATH"; inv
  check "default + a fresh cache dir that fails its re-check + a suite that exits 116 then 0: the step FAILS, the suite ran exactly ONCE" "1 1 yes no" "$RC $(cnt) $(suiteline FAIL) $(has "$OUT" 'selftests: 1 passed')"
  : > "$C/count"
  rm -rf "$C/xdg"; mkdir "$C/xdg" # the first run left a group-writable directory behind (a pre-flight 116 now, a degrade): start fresh
  printf '#!/usr/bin/env bash\necho x >> "%s"\necho "2 ok, 0 failed"\nexit 0\n' "$C/count" > "$R/$SUITE"
  erx "PATH=$C/shim:$PATH"; inv
  check "default + the same shim + a passing suite: PASSES, ran once, ok (uncached fallback), the wrapper's notice visible, nothing stored" "0 1 yes yes 0" "$RC $(cnt) $(suiteline ok) $(has "$(<"$C/err")" 'not caching this run') $(entries)"
}
t_degrade_cachedir() {
  # a GATE_CACHE_DIR the caller named is never degraded, in default mode too: no pre-flight, the wrapped run is final.
  # Here it lies inside the work tree and git does not ignore it: the wrapper refuses (116) before anything runs.
  newcase degradecdir "$GOOD_TABLE"
  erx "GATE_CACHE_DIR=$R/not-ignored"; inv
  check "default + GATE_CACHE_DIR inside the tree and not ignored: the step FAILS, the suite did not run" "1 0 yes" "$RC $(cnt) $(suiteline FAIL)"
  check "default + a bad GATE_CACHE_DIR: the wrapper's message is on stderr, no uncached line, no ok" "yes no no" "$(has "$(<"$C/err")" 'gate-run-cached: ') $(has "$(<"$C/err")" 'running the suite uncached') $(has "$OUT" 'selftests: 1 passed')"
}
t_degrade_fails() {
  # a degrade whose uncached run FAILS fails the step: no usable cache location AND a failing suite
  newcase degradefails "$GOOD_TABLE"
  echo 1 > "$C/rc"
  erx -u HOME -u XDG_CACHE_HOME; inv
  check "default + HOME unset + a failing suite: degraded, the suite ran once (uncached), the step FAILS" "1 1 yes 1" "$RC $(cnt) $(suiteline FAIL) $(errlines)"
}

t_scratch_outside_tree() { # a recorder whose TMPDIR is INSIDE the checkout (a local run): the suite still passes (proof the scratch root is moved out)
  # The probe lives in .evidence/: inside the checkout (the suite's prefix test sees it) but dropped by run-once's tree_id (own_dirs_out and the untracked filter),
  # so a suite running beside this one never sees an untracked file and no `+unstable` line can come from it. Proved below: the identity is equal before, during, after.
  local d out rc made=0 before during during2 after
  [ -d "$root/.evidence" ] || made=1
  d="$root/.evidence/wiring-tmpdir-probe.$$"; PROBE_D=$d
  before=$(cd "$root" && bash -c '. scripts/run-once.sh; tree_id' 2>&1)
  mkdir -p "$d"; : > "$d/x"
  during=$(cd "$root" && bash -c '. scripts/run-once.sh; tree_id' 2>&1)
  out=$(TMPDIR="$d" WIRING_ONLY=real_table capped 200 bash "$SELF" 2>&1 </dev/null); rc=$?
  during2=$(cd "$root" && bash -c '. scripts/run-once.sh; tree_id' 2>&1)
  rm -rf -- "$d"; PROBE_D=""; [ "$made" = 0 ] || rmdir "$root/.evidence" 2>/dev/null || :
  after=$(cd "$root" && bash -c '. scripts/run-once.sh; tree_id' 2>&1)
  check "scratch root: with TMPDIR inside the checkout the real-table case still passes (rc 0, no refused cache directory)" "0 no" "$rc $(has "$out" 'cache directory refused')"
  check "scratch root: the probe never changes the tree identity (before = during = after the nested run = after cleanup)" "same" "$([ "$before" = "$during" ] && [ "$before" = "$during2" ] && [ "$before" = "$after" ] && echo same || echo "differs: $before | $during | $during2 | $after")"
}
CASE_LIST="scratch_outside_tree default off empty garbage ci_value readonly nesting nesting_unset attest ingate_attest ingate_attest_env ingate_runonce ingate_direct reason cached input_change run_id ci verify not_in_table refused failing degrade degrade_explicit degrade_dir degrade_116 degrade_ask degrade_shim degrade_cachedir degrade_fails typo real_table"
# Bounded parallel fan-out (WIRING_JOBS, default 6; no `wait -n`, no polling): every case works in its own $T/<name> directory, so the cases are
# disjoint. Worker w runs cases w, w+JOBS, ... in a background subshell with its own counters; the parent waits for all workers and replays the
# per-case outputs (and counts, and skips) in the registration order, so the output is the sequential one.
run_cases() {
  local c n=0 w jobs=${WIRING_JOBS:-6} i p cs fl sk
  local -a list=() pids=()
  # a case named twice (the --mutations control lists real_table etc. once per mutant) runs ONCE: two workers in one $T/<name> would race
  for c in ${WIRING_ONLY:-$CASE_LIST}; do
    case " ${list[*]-} " in *" $c "*) ;; *) list+=("$c") ;; esac
  done
  case $jobs in ''|*[!0-9]*|0) jobs=1 ;; esac
  mkdir -p "$T/par"
  w=0
  while [ "$w" -lt "$jobs" ]; do
    (
      i=$w
      while [ "$i" -lt "${#list[@]}" ]; do
        CASES=0; FAILED=0; SKIPS=()
        "t_${list[$i]}" >"$T/par/$i.out" 2>&1
        echo "$CASES $FAILED" >"$T/par/$i.cnt"
        for sk in ${SKIPS[@]+"${SKIPS[@]}"}; do printf '%s\n' "$sk"; done >"$T/par/$i.skip"
        i=$((i + jobs))
      done
    ) </dev/null &
    pids+=($!); w=$((w + 1))
  done
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p"; done
  i=0
  while [ "$i" -lt "${#list[@]}" ]; do
    cat "$T/par/$i.out" 2>/dev/null
    cs=0; fl=1; read -r cs fl <"$T/par/$i.cnt" 2>/dev/null || { echo "  FAIL case ${list[$i]} produced no result"; cs=1; fl=1; }
    CASES=$((CASES + cs)); FAILED=$((FAILED + fl))
    while IFS= read -r sk; do SKIPS+=("$sk"); done <"$T/par/$i.skip" 2>/dev/null
    i=$((i + 1))
  done
  local s; for s in ${SKIPS[@]+"${SKIPS[@]}"}; do printf 'skipped: %s\n' "$s"; done # BEFORE the summary: the count readers take the LAST `N ok`
  echo "$((CASES-FAILED)) ok, $FAILED failed, ${#SKIPS[@]} skipped"
  [ "$CASES" -gt 0 ] || exit 2
  [ "$FAILED" -eq 0 ]
}

MUTATIONS='off-check-removed@@off=  :@@off
default-is-off@@off=  case "${GATE_CACHE:-}" in on|readonly|verify) ;; *) return 1 ;; esac@@default empty
run-id-check-removed@@runid=  :@@run_id
ci-check-removed@@ci=  :@@ci
in-gate-check-removed@@ingate=  :@@ingate_attest ingate_runonce ingate_direct
ci-check-weakened-to-equals-true@@ci=  [[ "${CI:-}" != true && "${GITHUB_ACTIONS:-}" != true ]] || { CACHE_WHY=x; return 0; }@@ci_value
garbage-accepted@@garbage=  :@@garbage
reason-printed-for-unset@@explicit=  case "${GATE_CACHE:-}" in ""|on|readonly|verify) if cache_refused; then echo "gate-cache: not used: $CACHE_WHY" >&2; fi ;; esac@@reason
reason-line-removed@@explicit=  :@@reason
hint-printed-without-a-hit@@hint=  echo "selftests: $nc served from the cache -- GATE_CACHE=off make selftests runs them"@@default
hint-removed@@hint=  :@@default empty
cache-switch-dropped-by-clean-start@@keep=ALLOW_EXTRA=()@@off readonly
hit-recorded-as-ok@@hit=      :@@cached
refused-treated-as-pass@@refused=          116|117|118|119) rc=0 ;;@@refused
table-lookup-always-true@@lookup=    if true; then read -ra ws <<<"${e#*|}"; for w in "${ws[@]}"; do CFLAGS+=(--inputs "$w"); done; return 0; fi@@not_in_table
degrade-removed@@degrade=          116) ;;@@degrade
degrade-applied-to-explicit-on@@preflight=      if [[ -z "${GATE_CACHE_DIR:-}" ]]; then@@degrade_explicit
preflight-117-degrades@@preflightother=          *) echo "gate-cache: not used: $PF_MSG; running the suite uncached" >&2; plain=1 ;;@@typo
preflight-skipped@@preflight=      if false; then@@degrade
suite-rerun-after-a-wrapped-116@@rerun=          116) tl=$(bash scripts/run-once.sh --quiet --count "selftest:$t" -- bash "$t"); rc=$? ;;@@degrade_shim degrade_ask
degrade-with-explicit-cache-dir@@cachedir=      if [[ -z "${GATE_CACHE:-}" ]]; then@@degrade_cachedir
real-table-input-typo@@realtable=  "scripts/tests/gate-run-cached-selftest.sh|scripts/tests/gate-run-cached-selftest.sh scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh scripts/typo.sh"@@real_table
real-table-suite-missing@@realtable=  "scripts/tests/no-such-selftest.sh|scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh"@@real_table
real-table-listing-empty@@listcached=list_cached() { local e t; return@@real_table
gate-cache-dir-dropped-by-clean-start@@keep=ALLOW_EXTRA=(GATE_CACHE)@@degrade_dir
uncached-run-failure-swallowed@@swallow=        tl=$(bash scripts/run-once.sh --quiet --count "selftest:$t" -- bash "$t"); rc=0@@degrade_fails'

mutate_line() { # file id replacement
  REPL=$3 ID=$2 awk '{ if (index($0, "# MUT:" ENVIRON["ID"]) && $0 ~ ("# MUT:" ENVIRON["ID"] "( |$)")) print ENVIRON["REPL"]; else print }' "$1" > "$1.m" && mv "$1.m" "$1"
}
run_mutations() {
  local line id spec mid repl cases d out base red=0 bad=0
  mkdir -p "$T/mut"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line%%@@*}; line=${line#*@@}; spec=${line%%@@*}; cases=${line#*@@}
    [ -z "${MUT_ONLY:-}" ] || [ "$id" = "$MUT_ONLY" ] || continue # default run: only the one mutation
    mid=${spec%%=*}; repl=${spec#*=}
    d="$T/mut/$id"; mkdir -p "$d"; cp "$ER_SUBJECT" "$d/evidence-record.sh"
    mutate_line "$d/evidence-record.sh" "$mid" "$repl"
    if cmp -s "$ER_SUBJECT" "$d/evidence-record.sh"; then printf 'ERROR %-26s mutation did not change the script (marker missing?)\n' "$id"; bad=$((bad + 1)); continue; fi
    if ! /bin/bash -n "$d/evidence-record.sh" 2>"$d/syntax"; then printf 'ERROR %-26s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; bad=$((bad + 1)); continue; fi
    out=$(WIRING_ER_SUBJECT="$d/evidence-record.sh" WIRING_ONLY="$cases" bash "$SELF" 2>&1 </dev/null); base=$?
    if [ "$base" -eq 1 ]; then printf 'RED   %-26s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -1 | cut -c1-140)"; red=$((red + 1))
      echo "MUTATION-RED: $id"
    else printf 'GREEN %-26s case(s) [%s] still pass: that condition is unguarded\n' "$id" "$cases"; bad=$((bad + 1)); fi
  done <<EOF
$MUTATIONS
EOF
  printf '%s RED, %s not RED\n' "$red" "$bad"
  [ "$bad" -eq 0 ]
}

if [ "${1:-}" = "--mutations" ]; then
  # the control: the unmutated copy, placed the same way, must pass every guarding case first
  all=$(awk -F'@@' 'NF { printf "%s ", $3 }' <<<"$MUTATIONS")
  [ -z "${MUT_ONLY:-}" ] || all=$(awk -F'@@' -v m="$MUT_ONLY" '$1 == m { print $3 }' <<<"$MUTATIONS")
  cout=$(WIRING_ONLY="$all" run_cases 2>&1); crc=$?
  if [ "$crc" -ne 0 ]; then
    printf '%s\n' "$cout" | grep -E '^  FAIL|failed,' | head -n 5 >&2
    echo "FAIL control not green: mutants not run (the guarding cases fail on the unmutated script, rc=$crc)" >&2; exit 2
  fi
  run_mutations
  exit $?
fi
# default run: prove ONE mutation (restricted by MUT_ONLY, its killing case only); MUT_INNER stops the mutated run recursing, a set WIRING_ONLY is already an inner run
if [ -z "${MUT_INNER:-}" ] && [ -z "${WIRING_ONLY:-}" ]; then MUT_INNER=1 MUT_ONLY=garbage-accepted bash "$SELF" --mutations || { echo "FAIL: default-run mutation garbage-accepted not caught"; exit 1; }; fi
run_cases
