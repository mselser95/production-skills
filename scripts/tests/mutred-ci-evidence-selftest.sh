#!/usr/bin/env bash
# mutred-ci-evidence-selftest.sh -- the CI path writes the runtime mutation evidence (p608). `evidence-record.sh --run selftests` runs each suite through
# run-once.sh --quiet --count (or the gate cache); the `MUTATION-RED: <name>` lines of that run must become the SAME record scripts/run-suite.sh writes
# (scripts/mutred-record.sh, the one shared writer). Cases, over a scratch repo holding the REAL runners with fake suites:
#   count     a suite printing 2 MUTATION-RED lines -> record red=2 rc=0 (and the shared function is the one run-suite.sh uses)
#   replay    the same suite served from the gate cache (a HIT) -> the record says 2 again; a HIT whose entry has no stored count writes NO record
#   required  MUTATION_PROOF_EVIDENCE=required fails on a suite with 0 lines and names it; advisory (the default) lists it and exits 0; a bad value is refused
#   plumbing  mktemp failing inside the step: advisory exits 0 with a warning, required exits 2
# The last block plants ONE mutation per rule in a scratch copy of the script that owns it and demands the cases above turn RED.
# provenance: candidate  ttl: 2027-06-30  pinning: false
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE CI GITHUB_ACTIONS GATE_CACHE GATE_CACHE_DIR GATE_CACHE_CI SELFTEST_JOBS MUTATION_PROOF_EVIDENCE SUITE_STAMP_DIR
tbase=$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || tbase=/tmp
T=$(mktemp -d "$tbase/mutred-ci.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
ok=0 fail=0
check() { if [[ "$2" == "$3" ]]; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $MLABEL$1 (want '$2' got '$3')"; fi; }
key() { printf '%s' "$1" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1; }
MUTF="" MUTX="" MLABEL=""
# scenario NAME: a scratch repo (real runners, recorder with the suite list narrowed to the scratch suites), suites s1 (2 lines) and s0 (0 lines)
scenario() {
  C="$T/${SCN:-}$1"; R="$C/repo"; rm -rf "$C"; mkdir -p "$R/scripts/tests" "$R/benchmarks" "$C/xdg" "$C/tmp"
  local f
  for f in run-once.sh gate-run-cached.sh mutred-record.sh mutation-proof-check.sh; do cp "$root/scripts/$f" "$R/scripts/$f"; done
  awk '/^(SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ { match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH); print n "=("
         if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"'"; print ")"; skip = 1; next }
       skip { if ($0 ~ /^\)/) skip = 0; next }
       { print }' "$root/scripts/evidence-record.sh" >"$R/scripts/evidence-record.sh"
  if [[ -n "$MUTF" ]]; then sed -i.b "$MUTX" "$R/scripts/$MUTF"; cmp -s "$root/scripts/$MUTF" "$R/scripts/$MUTF" && { fail=$((fail+1)); echo "FAIL mutation $MLABEL did not change $MUTF"; }; rm -f "$R/scripts/$MUTF.b"; fi
  printf '#!/usr/bin/env bash\nmut() { :; }\necho "MUTATION-RED: one"\necho "MUTATION-RED: two"\necho "3 ok"\n' >"$R/scripts/tests/s1-selftest.sh"
  printf '#!/usr/bin/env bash\nmut() { :; }\necho "1 ok"\n' >"$R/scripts/tests/s0-selftest.sh"
  printf '# exemptions\n' >"$R/benchmarks/mutation-proof-exempt.tsv"
  printf '%s\t%s\n%s\t%s\n' scripts/tests/s1-selftest.sh scripts/tests/s1-selftest.sh scripts/tests/s0-selftest.sh scripts/tests/s0-selftest.sh >"$R/benchmarks/suite-inputs.tsv"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
# er [VAR=value ...]: the recorder, from the scratch repo; the recorder cleans its environment (SUITE_STAMP_DIR is not allowlisted), so the evidence is at the default place
er() { ( cd "$R" && env -u EVIDENCE_RUN_ID TMPDIR="$C/tmp" XDG_CACHE_HOME="$C/xdg" "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"; RC=$?; }
red_of() { awk -F'\t' '$1=="red" {print $2}' "$R/.git/suite-stamps/mutred/$(key "$1").rec" 2>/dev/null; }
rc_of() { awk -F'\t' '$1=="rc" {print $2}' "$R/.git/suite-stamps/mutred/$(key "$1").rec" 2>/dev/null; }
S1=scripts/tests/s1-selftest.sh S0=scripts/tests/s0-selftest.sh
cases() {
  scenario count
  er GATE_CACHE=off
  check "count: exit 0 (advisory)" 0 "$RC"
  check "count: s1 record red=2" 2 "$(red_of $S1)"
  check "count: s1 record rc=0" 0 "$(rc_of $S1)"
  check "count: s0 record red=0" 0 "$(red_of $S0)"
  er GATE_CACHE=off MUTATION_PROOF_EVIDENCE=advisory
  check "advisory: exit 0" 0 "$RC"
  check "advisory: lists the suite with no proven mutation" 1 "$(grep -c "NO-MUTATION-RED $S0" "$C/out")"
  check "advisory: does not list the suite that is proven" 0 "$(grep -c "NO-MUTATION-RED $S1" "$C/out")"
  er GATE_CACHE=off MUTATION_PROOF_EVIDENCE=required
  check "required: exit 1 on a suite with 0 lines" 1 "$RC"
  check "required: names it" 1 "$(grep -c "NO-MUTATION-RED $S0" "$C/out")"
  er GATE_CACHE=off MUTATION_PROOF_EVIDENCE=bogus
  check "bad mode: refused with 2" 2 "$RC"
  # mktemp forced to fail (a shim first on PATH, failing only for the step's own template): advisory must not change the exit code, required fails closed
  mkdir -p "$C/shim"; real_mktemp=$(command -v mktemp)
  printf '#!/bin/sh\ncase "$*" in *er-mutred*) exit 1 ;; esac\nexec %s "$@"\n' "$real_mktemp" >"$C/shim/mktemp"; chmod +x "$C/shim/mktemp"
  er GATE_CACHE=off MUTATION_PROOF_EVIDENCE=advisory PATH="$C/shim:$PATH"
  check "mktemp fails, advisory: exit 0" 0 "$RC"
  check "mktemp fails, advisory: a warning line" 1 "$(grep -c 'mutation-proof evidence: cannot create a temp file' "$C/out")"
  er GATE_CACHE=off MUTATION_PROOF_EVIDENCE=required PATH="$C/shim:$PATH"
  check "mktemp fails, required: exit 2" 2 "$RC"
  scenario replay
  er GATE_CACHE=on
  check "replay: first run (a MISS) records 2" 2 "$(red_of $S1)"
  rm -rf "$R/.git/suite-stamps"
  er GATE_CACHE=on
  check "replay: the second run is a cache HIT (both suites cached)" 2 "$(grep -c ' cached$' "$C/out")"
  check "replay: the HIT replays 2, it does not invent one" 2 "$(red_of $S1)"
  check "replay: the HIT of the 0-line suite replays 0" 0 "$(red_of $S0)"
  rm -rf "$R/.git/suite-stamps"
  find "$C/xdg" -name '*.mutred' -delete 2>/dev/null
  er GATE_CACHE=on
  check "replay: a HIT whose entry stored no count writes NO record" "" "$(red_of $S1)"
  check "replay: and the suite is then reported missing, not proven" 1 "$(grep -c "NO-EVIDENCE-RECORD $S1" "$C/out")"
}
MLABEL="mutant: "
# perf: the control and the 12 mutants are independent (each owns its scratch dirs through SCN), so they run 4 wide as subshell jobs with per-job
# output files; every rc is read and the output replayed in the original order. A mutant job reports only whether ANY case failed.
JOBS_L=() JOBS_F=() JOBS_X=()
mutant() { JOBS_L+=("$1"); JOBS_F+=("$2"); JOBS_X+=("$3"); }   # label file sed-expr: one planted change; the cases must report a failure
mutant count-line-lost mutred-record.sh 's/\^MUTATION-RED: \[\^ \]/^MUTATION-REDX [^ ]/'
mutant gate-mutred-line-lost run-once.sh 's/printf .gate-mutred: %s\\n. "\$(mutred_count "\$tmp")"/true/'
mutant ci-parse-broken evidence-record.sh 's/s\/\^gate-mutred: /s\/^gate-mutredX: /'
mutant invented-count evidence-record.sh 's/^  if (( rc != 0 )); then mutred_write/  n=${n:-0}\n&/'
mutant sidecar-not-stored gate-run-cached.sh 's|> "\$cache/\$key.mutred" 2>/dev/null|> "$cache/$key.mutredX" 2>/dev/null|'
mutant hit-not-replayed gate-run-cached.sh "s/'gate-cache: MUTRED %s/'gate-cache: MUTREX %s/"
mutant required-not-failing evidence-record.sh 's/if \[\[ "\$mode" == required \]\]; then return 1; fi/if [[ "$mode" == required ]]; then return 0; fi/'
mutant advisory-fails evidence-record.sh 's/ADVISORY (MUTATION_PROOF_EVIDENCE=required makes this a failure)"; return 0/ADVISORY"; return 1/'
mutant bad-mode-accepted evidence-record.sh 's/\*) echo "evidence-record: MUTATION_PROOF_EVIDENCE=.*return 2 ;; esac/*) ;; esac/'
mutant advisory-guard-removed evidence-record.sh 's/\[\[ "\$mode" == required \]\] \&\& return 2; echo "mutation-proof evidence: ADVISORY (skipped; /return 2; echo "mutation-proof evidence: ADVISORY (skipped; /'
mutant step-not-run evidence-record.sh 's/^  mutation_evidence_step$/  :/'
mutant record-not-written evidence-record.sh 's/^  record_mutred "\$t" "\$rc" "\$tl"$/  :/'
run_job() { # idx: 0 = the control (its ok/fail and output are its own); n>0 = mutant n-1
  local i=$1
  ( SCN="j$i."; ok=0 fail=0
    if (( i > 0 )); then MUTF=${JOBS_F[i-1]} MUTX=${JOBS_X[i-1]} MLABEL="mutant ${JOBS_L[i-1]}: "; cases >"$T/job$i.out" 2>&1
    else cases >"$T/job$i.out" 2>&1; fi
    echo "$ok $fail" >"$T/job$i.res" ) 
  echo $? >"$T/job$i.rc"
}
n=${#JOBS_L[@]}; i=0
while (( i <= n )); do
  pids=()
  for (( k = 0; k < 4 && i <= n; k++, i++ )); do run_job "$i" & pids+=($!); done
  wait "${pids[@]}"
done
for (( i = 0; i <= n; i++ )); do
  if [[ "$(cat "$T/job$i.rc" 2>/dev/null)" != 0 || ! -s "$T/job$i.res" ]]; then fail=$((fail+1)); echo "FAIL job $i did not complete"; continue; fi
  read -r jok jfail <"$T/job$i.res"
  if (( i == 0 )); then cat "$T/job0.out"; ok=$((ok+jok)); fail=$((fail+jfail))
  elif (( jfail > 0 )); then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutation ${JOBS_L[i-1]} stayed GREEN"; fi
done
echo "mutred-ci-evidence-selftest: $ok ok, $fail failed"
exit $(( fail > 0 ))
