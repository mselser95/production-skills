#!/usr/bin/env bash
# shellcheck disable=SC2154  # work, probe, fixture, ... come from the sourced core
# single-suite-run-c-selftest.sh -- part c of the suite-run selftest (the engine, the scenario table and the ownership of each scenario: single-suite-run-core.sh).
export SSR_PART=c

# MUTATION CASES (p705b): one planted change per COPY of verify-standard.sh, staged in the case's own root $work/m-<name> (the copy, its
# lifted block and a real-vs-mutant fixture pair all live INSIDE that root, so no relative path reaches another copy). The block is lifted
# from the copy with the engine's own anchors. The anchor must hit EXACTLY once, the mutant must differ from the original and must parse
# (bash -n), else FAIL. The real block must give EXACTLY <real-want> and the mutant EXACTLY <mut-want>, each "name|VERDICT|evidence" of the
# named row with the fixture path masked; any other text (a crash, no row) is not RED. A plain run needs no -race: the mutants live in c's
# own scenario space (one fixture run per side).
_mut_fail=0; mfails=0
mrun() { # root kind blockfile row -> the named row line, fixture path masked
  local d="$1/fx" r
  fixture "$d" "$2" modes; export GO_LOG="$d/go.log" ROWS_FILE="$d/rows.txt"; : > "$GO_LOG"; : > "$ROWS_FILE"
  ( cd "$d" && export PATH="$work/shim:$PATH" COVERAGE_MIN=0 GO_SHIM_REJECT_RACE=0 GO_SHIM_DROP_OK= && eval "$(<"$3")" ) >"$d/probe.out" 2>&1
  r="$(awk -F'|' -v n="$4" '$1==n' "$ROWS_FILE")"; printf '%s' "${r//"$d"/<fx>}"
}
mutant() { # name old new kind row real-want mut-want
  local md r m b; md="$(mktemp -d "$work/m-$1.XXXXXX")" || return 1; mkdir -p "$md/real" "$md/mut"   # a FRESH root per run (the proof, its crash, its neuter)
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$md/vs.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$md/vs.sh" ||
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  ! bash -n "$md/vs.sh"; then
    echo "  FAIL [mutation $1]: anchor not found exactly once, mutant identical to the original, or it does not parse" >&2; _mut_fail=$((_mut_fail+1)); return 0
  fi
  for b in "$probe" "$md/vs.sh"; do
    awk '/^# --- the suite runs ONCE/{on=1} /^# tests\/prod LOC ratio/{on=0; seen=1} on{print} END{exit seen ? 0 : 1}' "$b" \
      | grep -vE '^(if shard_run [a-z]+; then|fi)[[:space:]]+# @shard-(begin [a-z]+|end)[[:space:]]*$' > "$md/$(basename "$b").blk"
  done
  r="$(mrun "$md/real" "$4" "$md/verify-standard.sh.blk" "$5")"; m="$(mrun "$md/mut" "$4" "$md/vs.sh.blk" "$5")"
  if [[ "$r" == "$6" && "$m" == "$7" ]]; then echo "MUTATION-RED: $1"
  else echo "  FAIL [mutation $1 not RED]: real='$r' want '$6'; mutant='$m' want '$7'" >&2; _mut_fail=$((_mut_fail+1)); fi
}
# GUARD PROOF (p705b): every mutant is also run as a CRASH (a real syntax error planted in the executable code it applies, on its own line) and as a NEUTER
# (its replacement made identical to the original). Neither may print MUTATION-RED: each must be refused with this case's own FAIL line. The two
# runs happen in a command substitution, so their refusals are consumed here and never counted as the suite's own failures.
mcase_mutant() { mutant "$@"; }
mcase_crash() {
  local a=("$@") o
  a[2]="${a[2]}"$'\n    @@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; mfails=$((mfails+1)); }
}
mcase_neuter() {
  local a=("$@") o
  a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; mfails=$((mfails+1)); }
}
# the three runs of one case are independent (each stages a FRESH root), so each is its own background job; output replays in the order of the original
mcase() { ssr_bg mcase_mutant "$@"; ssr_bg mcase_crash "$@"; ssr_bg mcase_neuter "$@"; }
ssr_wrapper_cases() {
# 1. the -race flag dropped from the probe-owned run -> a real data race is never seen
mcase race-flag-dropped 'suite_flags=(-race -count=1)' 'suite_flags=(-count=1)' racy race \
  'race|FAIL|WARNING: DATA RACE (in example.com/suitefix/q) (probe-owned -race run)' \
  'race|PASS|race detector clean (probe-owned -race run, coverage profile captured)'
# 2. the plain run of race-tag-divergent packages skipped -> a test skipped under -race that is RED without it passes (THE v4 blocker)
mcase divergent-plain-run-skipped 'if (( n_extra > 0 )); then
    # shellcheck' 'if false; then
    # shellcheck' raceskip tests \
  'tests|FAIL|red WITHOUT the race tag (its files differ under -race, so the -race run could not stand for it): --- FAIL: TestAllocs (0.00s) -- s_test.go:9: red without the race tag (in example.com/suitefix/s)' \
  'tests|PASS|3 packages ok (probe-owned -race run); 1 package(s) also run without the race tag'
}
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/single-suite-run-core.sh"
ssr_wrapper_cases
if (( _mut_fail + mfails )); then echo "single-suite-run-c-selftest: FAIL -- $((_mut_fail+mfails)) mutation case(s) not RED" >&2; exit 1; fi
