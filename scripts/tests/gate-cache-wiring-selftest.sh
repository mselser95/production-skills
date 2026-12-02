#!/usr/bin/env bash
# gate-cache-wiring-selftest.sh -- scripts/evidence-record.sh serves a suite from the gate cache ONLY when it is OPTED
# IN: the suite is in CACHED_SUITES, GATE_CACHE is on|readonly|verify in the recorder's own environment, EVIDENCE_RUN_ID
# is unset or empty, CI and GITHUB_ACTIONS are unset or empty (any non-empty value is CI). Everywhere else (default, off,
# empty, a run id, CI=1, a suite outside the table) the suite runs exactly as before, and a cached suite is reported as
# `cached` (never `ok`) and counted apart in the summary. A garbage GATE_CACHE fails the step before any suite runs. A
# wrapper refusal (exit 117/118/119) FAILS the step. A recorder nested inside a gate (run-once.sh strips the caller's
# GATE_CACHE and forces EVIDENCE_IN_GATE=1 into every gate) never serves from the cache, not even when the gate command
# sets GATE_CACHE itself with no run id: proven with the nesting reproducer, a modelled `--attest`, a gate that sets the
# opt-in (`env GATE_CACHE=on ...`) and a direct EVIDENCE_IN_GATE=1. The cache itself is proven by
# gate-run-cached-selftest.sh; this proves the WIRING only.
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

T=$(mktemp -d "${TMPDIR:-/tmp}/gate-cache-wiring.XXXXXX") || exit 2
cleanup() { case $T in */gate-cache-wiring.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
mkdir -p "$T/home" "$T/tmp"; export HOME="$T/home" TMPDIR="$T/tmp"

TAB=$'\t'
CASES=0; FAILED=0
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
  printf '#!/usr/bin/env bash\necho x >> "%s"\nrc=0; [ -f "%s" ] && read -r rc < "%s"\nexit "$rc"\n' "$C/count" "$C/rc" "$C/rc" > "$R/$SUITE"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
# er [VAR=value ...]: the recorder in the case repo, no run id unless given; RC, OUT
er() {
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID ZZ_DIRTY=1 "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?; OUT=$(<"$C/out")
}
cnt() { local n=0 l; while IFS= read -r l; do n=$((n + 1)); done < "$C/count"; echo "$n"; }
suiteline() { local want; printf -v want '  %-52s %s' fake-selftest.sh "$1"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
has() { if [[ "$1" == *"$2"* ]]; then echo yes; else echo no; fi; }
entries() { find "$C/xdg" -type f \( -name '[0-9a-f]*' -o -name '.entry.*' \) 2>/dev/null | wc -l | tr -d ' '; } # ENTRY files only (the log and the cache directory are not entries)

t_default() {
  newcase default "$GOOD_TABLE"
  er; er
  check "default (GATE_CACHE unset): executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  check "default: no cache artefact, no gate-cache line, old summary" "0 no yes" "$(entries) $(has "$OUT" 'gate-cache') $(has "$OUT" 'selftests: 1 passed')"
}
t_off_empty() {
  newcase offempty "$GOOD_TABLE"
  er GATE_CACHE=off; er GATE_CACHE=off
  check "GATE_CACHE=off: executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=; er GATE_CACHE=
  check "GATE_CACHE empty: executed twice more, never cached" "4 yes" "$(cnt) $(suiteline ok)"
  check "off and empty: no cache artefact was created" 0 "$(entries)"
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
  # the reviewer's reproducer: a recorded gate command that ITSELF sets the opt-in, two --attest runs, no run id anywhere
  newcase ingateattest "$GOOD_TABLE" "probe-selftests|env GATE_CACHE=on make --no-print-directory selftests"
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
  # the same through plain run-once.sh (no GATES entry), the opt-in set by the gate command, no run id
  newcase ingaterunonce "$GOOD_TABLE"
  local rc1 rc2
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/run-once.sh x -- env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc1=$?
  ( cd "$R" && capped 60 env -u EVIDENCE_RUN_ID bash scripts/run-once.sh x -- env GATE_CACHE=on bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; rc2=$?
  OUT=$(<"$C/out")
  check "run-once x -- env GATE_CACHE=on recorder, no run id: exit 0 twice, the suite ran both times" "0 0 2" "$rc1 $rc2 $(cnt)"
  check "run-once x -- env GATE_CACHE=on recorder: never cached, no HIT line, no cache artefact" "no no 0" "$(has "$OUT" 'cached') $(has "$OUT" 'gate-cache') $(entries)"
}
t_ingate_direct() {
  # the marker alone, set by the caller of the recorder: the cache is never used, even with a warm entry
  newcase ingatedirect "$GOOD_TABLE"
  er GATE_CACHE=on EVIDENCE_IN_GATE=1; er GATE_CACHE=on EVIDENCE_IN_GATE=1
  check "EVIDENCE_IN_GATE=1 with GATE_CACHE=on: executed twice, never cached" "2 yes 0" "$(cnt) $(suiteline ok) $(entries)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=0
  check "EVIDENCE_IN_GATE=0 (any non-empty value is a gate): executed again, never cached" "3 yes 0" "$(cnt) $(suiteline ok) $(entries)"
  # the positive control, in the same repo: without the marker the opt-in IS served, and a warm entry is not served to a gate
  er GATE_CACHE=on; er GATE_CACHE=on
  check "no marker, opted in: the first run stores (executes), the second is served as cached" "4 yes" "$(cnt) $(suiteline cached)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=1
  check "a warm entry exists, EVIDENCE_IN_GATE=1: executed, not served" "5 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on EVIDENCE_IN_GATE=
  check "EVIDENCE_IN_GATE empty counts as unset (served from the warm entry)" "5 yes" "$(cnt) $(suiteline cached)"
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
}
t_ci() {
  newcase ci "$GOOD_TABLE"
  er GATE_CACHE=on CI=true; er GATE_CACHE=on CI=true
  check "CI=true: executed twice, never cached" "2 yes" "$(cnt) $(suiteline ok)"
  er GATE_CACHE=on GITHUB_ACTIONS=true
  check "GITHUB_ACTIONS=true: executed again, never cached" "3 yes" "$(cnt) $(suiteline ok)"
  check "CI: no cache artefact was created" 0 "$(entries)"
}
t_verify() {
  newcase verify "$GOOD_TABLE"
  er GATE_CACHE=verify; er GATE_CACHE=verify
  check "GATE_CACHE=verify reaches the wrapper: the second run re-executes, reported ok" "2 yes" "$(cnt) $(suiteline ok)"
}
t_not_in_table() {
  # a stub `bash` first on PATH records the argv of every `bash ...` call, then runs the real one
  newcase notable "$GOOD_TABLE"
  rm -f "$R/$SUITE"; printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 0\n' "$C/count" > "$R/scripts/tests/other-selftest.sh"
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

CASE_LIST="default off_empty garbage ci_value readonly nesting attest ingate_attest ingate_runonce ingate_direct cached input_change run_id ci verify not_in_table refused failing"
run_cases() {
  local c
  for c in ${WIRING_ONLY:-$CASE_LIST}; do "t_$c"; done
  echo "$((CASES-FAILED)) ok, $FAILED failed"
  [ "$CASES" -gt 0 ] || exit 2
  [ "$FAILED" -eq 0 ]
}

MUTATIONS='opt-in-check-removed@@optin=  :@@default off_empty nesting attest
run-id-check-removed@@runid=  :@@run_id
ci-check-removed@@ci=  :@@ci
in-gate-check-removed@@ingate=  :@@ingate_attest ingate_runonce ingate_direct
ci-check-weakened-to-equals-true@@ci=  [[ "${CI:-}" != true && "${GITHUB_ACTIONS:-}" != true ]] || return 1@@ci_value
garbage-accepted@@garbage=  :@@garbage
cache-switch-dropped-by-clean-start@@keep=ALLOW_EXTRA=()@@cached readonly
hit-recorded-as-ok@@hit=      :@@cached
refused-treated-as-pass@@refused=        117|118|119) rc=0 ;;@@refused
table-lookup-always-true@@lookup=    if true; then read -ra ws <<<"${e#*|}"; for w in "${ws[@]}"; do CFLAGS+=(--inputs "$w"); done; return 0; fi@@not_in_table'

mutate_line() { # file id replacement
  REPL=$3 ID=$2 awk '{ if (index($0, "# MUT:" ENVIRON["ID"]) && $0 ~ ("# MUT:" ENVIRON["ID"] "( |$)")) print ENVIRON["REPL"]; else print }' "$1" > "$1.m" && mv "$1.m" "$1"
}
run_mutations() {
  local line id spec mid repl cases d out base red=0 bad=0
  mkdir -p "$T/mut"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line%%@@*}; line=${line#*@@}; spec=${line%%@@*}; cases=${line#*@@}
    mid=${spec%%=*}; repl=${spec#*=}
    d="$T/mut/$id"; mkdir -p "$d"; cp "$ER_SUBJECT" "$d/evidence-record.sh"
    mutate_line "$d/evidence-record.sh" "$mid" "$repl"
    if cmp -s "$ER_SUBJECT" "$d/evidence-record.sh"; then printf 'ERROR %-26s mutation did not change the script (marker missing?)\n' "$id"; bad=$((bad + 1)); continue; fi
    if ! /bin/bash -n "$d/evidence-record.sh" 2>"$d/syntax"; then printf 'ERROR %-26s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; bad=$((bad + 1)); continue; fi
    out=$(WIRING_ER_SUBJECT="$d/evidence-record.sh" WIRING_ONLY="$cases" bash "$SELF" 2>&1 </dev/null); base=$?
    if [ "$base" -eq 1 ]; then printf 'RED   %-26s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -1 | cut -c1-140)"; red=$((red + 1))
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
  WIRING_ONLY="$all" run_cases >/dev/null || { echo "baseline: the guarding cases fail on the unmutated script" >&2; exit 2; }
  run_mutations
  exit $?
fi
run_cases
