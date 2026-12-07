#!/usr/bin/env bash
# evidence-cache-ci-selftest.sh -- proves the CI MODE of the suite cache in scripts/evidence-record.sh (batch 8).
# CI mode is GATE_CACHE_CI=1 AND an explicit GATE_CACHE=readonly|verify. Only then may a recorded run (a run id, CI set)
# serve a suite from the cache. A hit is ATTESTED, never executed: it is written to cache-hits.tsv beside the results
# file and NEVER to results.tsv. Every other combination under CI (GATE_CACHE unset, on, off, a GATE_CACHE_CI that is not
# exactly 1, a recorded gate) executes. A miss executes through run-once.sh and writes its executed line; readonly stores
# nothing. The cache itself is proven by gate-run-cached-selftest.sh; this proves the CI wiring.
# Usage: evidence-cache-ci-selftest.sh [--mutations]   (env CICACHE_ER_SUBJECT, CICACHE_ONLY: used by --mutations)
# provenance: candidate; ttl: 2027-03-05; pinning: true
# Hermetic: scratch git repos holding the REAL run-once.sh and gate-run-cached.sh, a copy of evidence-record.sh whose suite
# lists are replaced by one fake suite. HOME and XDG_CACHE_HOME are scratch; no network; stdin from /dev/null.
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/../.." && pwd)
SELF="$here/${BASH_SOURCE[0]##*/}"
ER_SUBJECT=${CICACHE_ER_SUBJECT:-$root/scripts/evidence-record.sh}
WRAPPER=$root/scripts/gate-run-cached.sh
[ -r "$ER_SUBJECT" ] && [ -r "$WRAPPER" ] && [ -r "$root/scripts/run-once.sh" ] || { echo "cicache: subject scripts missing" >&2; exit 2; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset EVIDENCE_RESULTS EVIDENCE_RUN_ID EVIDENCE_IN_GATE EVIDENCE_MAX_AGE EVIDENCE_CLEAN_ENV MAKEFLAGS MFLAGS CI GITHUB_ACTIONS \
  GATE_CACHE GATE_CACHE_CI GATE_CACHE_DIR GATE_CACHE_LOG GATE_CACHE_EPOCH XDG_CACHE_HOME

T=$(mktemp -d "${TMPDIR:-/tmp}/evidence-cache-ci.XXXXXX") || exit 2
cleanup() { case $T in */evidence-cache-ci.*) rm -rf -- "$T" ;; esac; }
trap cleanup EXIT
mkdir -p "$T/home" "$T/tmp"; export HOME="$T/home" TMPDIR="$T/tmp"

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-70s %s\n' "$1" "$3"
  else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
capped() { perl -e 'alarm shift; exec @ARGV' "$@"; }

SUITE=scripts/tests/fake-selftest.sh
TABLE="  \"$SUITE|$SUITE scripts/gate-run-cached.sh scripts/run-once.sh scripts/evidence-record.sh\""
mkrec() { # DEST: evidence-record.sh with the suite lists replaced by the one fake suite and the real table shape
  TBL=$TABLE awk '
    /^(GATES|SUITE_GLOBS|SUITE_TEMPLATE|SUITE_REQUIRED|CACHED_SUITES)=\(/ {
      match($0, /^[A-Z_]+/); n = substr($0, 1, RLENGTH)
      if (n == "GATES") { print; next }
      print n "=("
      if (n == "SUITE_GLOBS") print "  '"'"'scripts/tests/*-selftest.sh'"'"' '"'"'prod-new/modules/*/scripts/tests/*-selftest.sh'"'"'"
      if (n == "CACHED_SUITES") print ENVIRON["TBL"]
      print ")"; skip = 1; next }
    skip { if ($0 ~ /^\)/) skip = 0; next }
    { print }' "$ER_SUBJECT" > "$1"
}
newcase() { # NAME: C R, a committed scratch repo; $C/count has one line per execution of the fake suite
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/scripts/tests" "$C/xdg" "$C/ev"; : > "$C/count"
  export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  mkrec "$R/scripts/evidence-record.sh"
  printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 0\n' "$C/count" > "$R/$SUITE"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
cnt() { local n=0; while IFS= read -r _; do n=$((n + 1)); done < "$C/count"; echo "$n"; }
er() { # [VAR=value ...]: the recorder, a run id r1 and a results file in $C/ev unless the caller says otherwise
  ( cd "$R" && capped 60 env EVIDENCE_RUN_ID=r1 EVIDENCE_RESULTS="$C/ev/results.tsv" "$@" bash scripts/evidence-record.sh --run selftests ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?; OUT=$(<"$C/out")
}
suiteline() { local want; printf -v want '  %-52s %s' fake-selftest.sh "$1"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
nlines() { if [ -f "$1" ]; then local n=0; while IFS= read -r _; do n=$((n+1)); done < "$1"; echo "$n"; else echo 0; fi; }
entries() { find "$C/xdg" -type f \( -name '[0-9a-f]*' -o -name '.entry.*' \) 2>/dev/null | wc -l | tr -d ' '; }
warm() { er GATE_CACHE=on EVIDENCE_RUN_ID=; } # one executed run with no run id, no CI: the entry the CI cases may hit
RES() { echo "$C/ev/results.tsv"; }
HITS() { echo "$C/ev/cache-hits.tsv"; }
hitkey() { local k; k=$(<"$(HITS)"); k=${k#*$'\t'*$'\t'}; echo "${k%%$'\t'*}"; }

t_hit() { # a CI-mode HIT: cached, not executed, attested in the sidecar and absent from results.tsv
  newcase hit; warm
  check "warm: executed once" "0 1 yes" "$RC $(cnt) $(suiteline ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 GITHUB_ACTIONS=true
  check "CI mode readonly: served as cached, the suite did not run" "0 1 yes" "$RC $(cnt) $(suiteline cached)"
  check "the hit is NOT a results line (no executed line for it)" "0" "$(nlines "$(RES)")"
  check "the hit is ONE attested record: suite, key, run id, mode" "1 v1	scripts/tests/fake-selftest.sh	$(hitkey)	r1	readonly" "$(nlines "$(HITS)") $(<"$(HITS)")"
  check "the recorded key is 12 hex" "yes" "$([[ "$(hitkey)" =~ ^[0-9a-f]{12}$ ]] && echo yes || echo no)"
}
t_miss() { # a CI-mode MISS executes through run-once (an executed line) and readonly stores nothing
  newcase miss; warm
  printf '# edited\n' >> "$R/$SUITE"; ( cd "$R" && git add -A && git commit -qm edit ) >/dev/null 2>&1
  local e0; e0=$(entries)
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "CI mode, input changed: executed (ok), not served" "0 2 yes" "$RC $(cnt) $(suiteline ok)"
  check "the miss wrote ONE executed results line for the suite, no hit record" "1 0" "$(nlines "$(RES)") $(nlines "$(HITS)")"
  check "readonly stored nothing" "$e0" "$(entries)"
}
t_verify() { # verify RE-EXECUTES a hit (CACHE LIE detection): that is an executed line, never an attested hit
  newcase verify; warm
  er GATE_CACHE=verify GATE_CACHE_CI=1 CI=1
  check "CI mode verify: the suite RAN again on the hit, reported ok" "0 2 yes" "$RC $(cnt) $(suiteline ok)"
  check "CI mode verify: ONE executed results line, NO attested hit record" "1 0" "$(nlines "$(RES)") $(nlines "$(HITS)")"
}
t_unset() { # the dangerous default: CI mode requested but GATE_CACHE unset, on or off: never a hit
  newcase unset; warm
  er GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE UNSET, GATE_CACHE_CI=1: executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=on GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE=on, GATE_CACHE_CI=1: executed, never served" "0 3 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=off GATE_CACHE_CI=1 CI=1
  check "CI, GATE_CACHE=off, GATE_CACHE_CI=1: executed, never served" "0 4 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
}
t_flag() { # GATE_CACHE_CI must be exactly 1; readonly alone under CI keeps the old refusal
  newcase flag; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=true CI=1
  check "GATE_CACHE_CI=true (not 1): executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  er GATE_CACHE=readonly CI=1
  check "readonly under CI without GATE_CACHE_CI: executed, never served" "0 3 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
  check "that refusal is announced on stderr" "yes" "$([[ "$(<"$C/err")" == *"gate-cache: not used: EVIDENCE_RUN_ID is set"* ]] && echo yes || echo no)"
}
t_ingate() { # a recorder nested inside a recorded gate never uses the cache, CI mode or not
  newcase ingate; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1 EVIDENCE_IN_GATE=1
  check "CI mode inside a gate: executed, never served" "0 2 yes 0" "$RC $(cnt) $(suiteline ok) $(nlines "$(HITS)")"
}

# ---- the DERIVED rule: a suite is cached when it has a MEASURED row (no `.`) in benchmarks/suite-inputs.tsv ----
# newcase2 builds a scratch repo whose recorder has an EMPTY CACHED_SUITES, so the only source of inputs is the tsv:
#   fake-selftest.sh  row `data/in.txt`  (reads data/in.txt)   dot-selftest.sh  row `.`   norow-selftest.sh  no row at all
# data/other.txt is committed and declared by nobody. Every suite appends one line to $C/count.<name> per execution.
newcase2() { # NAME
  local s
  C="$T/$1"; R="$C/repo"
  case $C in "$T"/?*) rm -rf -- "$C" ;; esac
  mkdir -p "$R/prod-new/modules/m1/scripts/tests" "$R/scripts/tests" "$R/benchmarks" "$R/data" "$C/xdg" "$C/ev"; : > "$C/count"
  export XDG_CACHE_HOME="$C/xdg"
  cp "$root/scripts/run-once.sh" "$R/scripts/run-once.sh"; cp "$WRAPPER" "$R/scripts/gate-run-cached.sh"
  cp "$root/scripts/suite-inputs-check.sh" "$R/scripts/suite-inputs-check.sh"
  ( TABLE=""; mkrec "$R/scripts/evidence-record.sh" )
  printf 'one\n' > "$R/data/in.txt"; printf 'other\n' > "$R/data/other.txt"
  for s in fake dot norow; do
    printf '#!/usr/bin/env bash\necho x >> "%s"\n[ -f data/in.txt ] && read -r _ < data/in.txt\n[ -f data/flag-%s.txt ] && exit 1\nexit 0\n' "$C/count.$s" "$s" > "$R/prod-new/modules/m1/scripts/tests/$s-selftest.sh"; : > "$C/count.$s"
  done
  printf '#!/usr/bin/env bash\necho x >> "%s"\nexit 0\n' "$C/count.outside" > "$R/scripts/tests/outside-selftest.sh"; : > "$C/count.outside"
  printf '# test table\nscripts/tests/outside-selftest.sh\tdata/in.txt\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\nprod-new/modules/m1/scripts/tests/dot-selftest.sh\t.\n' > "$R/benchmarks/suite-inputs.tsv"
  ( cd "$R" && git init -q . && git add -A && git commit -qm base ) >/dev/null 2>&1
}
cnt2() { local n=0; while IFS= read -r _; do n=$((n + 1)); done < "$C/count.$1"; echo "$n"; }
line2() { local want; printf -v want '  %-52s %s' "$1-selftest.sh" "$2"; if [[ "$OUT" == *"$want"* ]]; then echo yes; else echo no; fi; }
commit2() { ( cd "$R" && git add -A && git commit -qm "$1" ) >/dev/null 2>&1; }
listing() { ( cd "$C/xdg" && find . -type f ! -name hits.log | sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done ); }

t_dhit() { # (a) unchanged declared inputs: the second run is a HIT and the suite's command did NOT run
  newcase2 dhit; warm
  check "warm: the measured suite executed once" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "derived row, inputs unchanged: HIT, the suite did not run (side-effect file)" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
}
t_dmiss() { # (b) one byte changed in a declared input: MISS, runs; (e) readonly stores nothing
  newcase2 dmiss; warm
  printf 'x' >> "$R/data/in.txt"; commit2 edit
  local before; before=$(listing)
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "one byte changed in a declared input: MISS, executed" "0 2 yes" "$RC $(cnt2 fake) $(line2 fake ok)"
  check "readonly never wrote the store (listing + checksums identical)" "$before" "$(listing)"
}
t_dout() { # (c) a change OUTSIDE the declared inputs is still a HIT (that is the point of narrow rows)
  newcase2 dout; warm
  printf 'changed\n' > "$R/data/other.txt"; commit2 other
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "change outside the declared inputs: still a HIT, did not run" "0 1 yes" "$RC $(cnt2 fake) $(line2 fake cached)"
}
t_dverify() { # (f) verify re-runs a hit: a suite that now fails (an undeclared flag file) is exit 118 inside the wrapper and RED here
  newcase2 dverify; warm
  : > "$R/data/flag-fake.txt"
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "contrast: readonly serves the stale hit (the lie verify exists to catch)" "0 yes" "$RC $(line2 fake cached)"
  er GATE_CACHE=verify GATE_CACHE_CI=1 CI=1
  check "verify, suite now fails on a hit: the recorder run is RED (exit 118 reported)" "1 yes" "$RC $([[ "$OUT" == *"gate-cache: exit 118"* ]] && echo yes || echo no)"
}
t_ddot() { # (g) a `.` row means unmeasured: executed every time, never a hit
  newcase2 ddot; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a . row is executed again under CI readonly (not served)" "0 2 yes" "$RC $(cnt2 dot) $(line2 dot ok)"
}
t_dnorow() { # (h) a suite with NO row is never cached: it runs every time
  newcase2 dnorow; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a suite with no row is executed again (design: uncached)" "0 2 yes" "$RC $(cnt2 norow) $(line2 norow ok)"
}
t_dslice() { # first slice: a MEASURED row outside prod-new/modules/*/scripts/tests/ is not cached yet
  newcase2 dslice; warm
  er GATE_CACHE=readonly GATE_CACHE_CI=1 CI=1
  check "a measured row outside the module-local glob is executed again (slice)" "0 2 yes" "$RC $(cnt2 outside) $(line2 outside ok)"
}
t_dguard() { # (d) the guard for (c): suite-inputs-check fails a suite that reads a file no pathspec of its row covers
  if ! command -v strace >/dev/null 2>&1; then echo "  SKIP guard: strace is not installed here (not counted; run it in the CI image)"; return 0; fi
  newcase2 dguard
  printf '#!/usr/bin/env bash\nread -r _ < data/in.txt\nread -r _ < data/other.txt\n' > "$R/prod-new/modules/m1/scripts/tests/fake-selftest.sh"; printf '# test table\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\ttool:bash\n' > "$R/benchmarks/suite-inputs.tsv"; commit2 reads-other
  local o rc; o=$(cd "$R" && capped 120 bash scripts/suite-inputs-check.sh prod-new/modules/m1/scripts/tests/fake-selftest.sh </dev/null 2>&1); rc=$?
  check "suite-inputs-check: an undeclared read of data/other.txt fails the row" "1 yes" "$rc $([[ "$o" == *UNDECLARED*data/other.txt* ]] && echo yes || echo no)"
  printf '# test table\nprod-new/modules/m1/scripts/tests/fake-selftest.sh\tprod-new/modules/m1/scripts/tests/fake-selftest.sh\tdata/in.txt\tdata/other.txt\ttool:bash\n' > "$R/benchmarks/suite-inputs.tsv"
  o=$(cd "$R" && capped 120 bash scripts/suite-inputs-check.sh prod-new/modules/m1/scripts/tests/fake-selftest.sh </dev/null 2>&1); rc=$?
  check "contrast: declaring it makes the same suite pass the check" "0" "$rc"
}
CASE_LIST="hit miss verify unset flag ingate dhit dmiss dout dverify ddot dnorow dslice dguard"

run_cases() {
  local c
  for c in ${CICACHE_ONLY:-$CASE_LIST}; do "t_$c"; done
  echo "$((CASES-FAILED)) ok, $FAILED failed"
  [ "$CASES" -gt 0 ] || exit 2
  [ "$FAILED" -eq 0 ]
}

MUTATIONS='ci-flag-not-required@@cicond=  :@@flag hit
ci-any-gate-cache-mode@@cimodes=  return 0@@unset flag
ci-mode-never-lifts-the-refusal@@cilift=  :@@hit verify
hit-not-recorded@@cirecord=      :@@hit
hit-recorded-as-executed@@cisink=  printf "v3\t%s\t%s\n" "$1" "$key" >>"${EVIDENCE_RESULTS:-.evidence/results.tsv}"@@hit
in-gate-check-removed@@ingate=  :@@ingate
dot-row-accepted@@tsvdot=  :@@ddot
no-row-accepted@@tsvnorow=  :@@dnorow
readonly-upgraded-to-on@@modepass=      tl=$(GATE_CACHE=on bash scripts/gate-run-cached.sh "${WARGS[@]}" </dev/null 2>"$ef"); rc=$?@@dmiss
verify-downgraded-to-readonly@@modepass=      tl=$(GATE_CACHE=readonly bash scripts/gate-run-cached.sh "${WARGS[@]}" </dev/null 2>"$ef"); rc=$?@@dverify
slice-glob-removed@@slice=  :@@dslice
derived-rule-removed@@tsvlookup=  return 1@@dhit dout'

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
    if cmp -s "$ER_SUBJECT" "$d/evidence-record.sh"; then printf 'ERROR %-30s mutation did not change the script (marker missing?)\n' "$id"; bad=$((bad + 1)); continue; fi
    if ! /bin/bash -n "$d/evidence-record.sh" 2>"$d/syntax"; then printf 'ERROR %-30s mutant does not parse: %s\n' "$id" "$(head -1 "$d/syntax")"; bad=$((bad + 1)); continue; fi
    out=$(CICACHE_ER_SUBJECT="$d/evidence-record.sh" CICACHE_ONLY="$cases" bash "$SELF" 2>&1 </dev/null); base=$?
    if [ "$base" -eq 1 ]; then printf 'RED   %-30s %s\n' "$id" "$(printf '%s\n' "$out" | grep '^  FAIL' | head -1 | cut -c1-120)"; red=$((red + 1))
    else printf 'GREEN %-30s case(s) [%s] still pass: that condition is unguarded\n' "$id" "$cases"; bad=$((bad + 1)); fi
  done <<EOF
$MUTATIONS
EOF
  printf '%s RED, %s not RED\n' "$red" "$bad"
  [ "$bad" -eq 0 ]
}

if [ "${1:-}" = "--mutations" ]; then
  all=$(awk -F'@@' 'NF { printf "%s ", $3 }' <<<"$MUTATIONS")
  CICACHE_ONLY="$all" run_cases >/dev/null || { echo "baseline: the guarding cases fail on the unmutated script" >&2; exit 2; }
  run_mutations
  exit $?
fi
run_cases
