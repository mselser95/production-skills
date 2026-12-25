#!/usr/bin/env bash
# single-suite-run-b-selftest.sh -- part b of the suite-run selftest (the engine, the scenario table and the ownership of each scenario: single-suite-run-core.sh).
export SSR_PART=b
mfails=0; mred=0

# MUTATION CASES (p696): one planted change per COPY of the lifted probe block, each copy and the fixture it runs over inside its own root
# ($work/mg-<name>). The anchor must hit exactly once, the copy must parse (bash -n) and differ from the original, else FAIL. The REAL block
# must give <row> = <real-verdict> carrying <real-needle> (exit <real-rc>), the mutant EXACTLY <mut-verdict> carrying <mut-needle> (exit <mut-rc>),
# all measured, never guessed; a crash (no row) is not RED.
# shellcheck disable=SC2154,SC2016  # work/probe/groups/block come from the sourced core; the mutants' anchors are literal text
ssm_run() { # ssm <name> <old> <new> <fixture kind> <script> <env words or ''> <pre-hook on $xd or ''> <row> <real-verd> <real-needle> <real-rc> <mut-verd> <mut-needle> <mut-rc>
  local n="$1" root="$work/mg-$1" v xd line rc cnt got_real got_mut
  rm -rf "$root"; mkdir -p "$root"; printf '%s\n' "$block" > "$root/real.sh"
  cnt="$(OLD="$2" SRC="$root/real.sh" python3 -I -c 'import os;print(open(os.environ["SRC"]).read().count(os.environ["OLD"]))')"
  if [[ "$cnt" != 1 ]]; then echo "  FAIL [mutation $n]: anchor hit ${cnt}x, want exactly once" >&2; mfails=$((mfails+1)); return 0; fi
  OLD="$2" NEW="$3" SRC="$root/real.sh" OUT="$root/mut.sh" python3 -I -c 'import os;s=open(os.environ["SRC"]).read();open(os.environ["OUT"],"w").write(s.replace(os.environ["OLD"],os.environ["NEW"]))'
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if cmp -s "$root/real.sh" "$root/mut.sh" || ! bash -n "$root/mut.sh"; then echo "  FAIL [mutation $n]: the mutant is identical to the original or does not parse" >&2; mfails=$((mfails+1)); return 0; fi
  for v in real mut; do
    xd="$root/fx-$v"; fixture "$xd" "$4" "$5"
    [[ -z "$7" ]] || eval "$7"
    export GO_LOG="$xd/go.log" ROWS_FILE="$xd/rows.txt"; : > "$GO_LOG"; : > "$ROWS_FILE"
    ( cd "$xd" && export PATH="$work/shim:$PATH" COVERAGE_MIN=0 GO_SHIM_REJECT_RACE=0 ${6:+$6} && eval "$(cat "$root/$v.sh")" ) >"$xd/probe.out" 2>&1; rc=$?
    line="$(awk -F'|' -v r="$8" '$1==r' "$ROWS_FILE")"
    printf '%s\n' "$rc" > "$root/$v.rc"; printf '%s\n' "$line" > "$root/$v.row"
  done
  got_real="$(cat "$root/real.row")"; got_mut="$(cat "$root/mut.row")"
  if [[ "$(cat "$root/real.rc")" == "${11}" && "$got_real" == "$8|$9|"*"${10}"* && "$(cat "$root/mut.rc")" == "${14}" && "$got_mut" == "$8|${12}|"*"${13}"* ]]; then
    mred=$((mred+1)); echo "MUTATION-RED: $n"
  else echo "  FAIL [mutation $n not RED]: real rc=$(cat "$root/real.rc") row='${got_real}' want $9/'${10}'/rc ${11}; mutant rc=$(cat "$root/mut.rc") row='${got_mut}' want ${12}/'${13}'/rc ${14}" >&2; mfails=$((mfails+1)); fi
}
ssm() { ssr_bg ssm_run "$@"; }   # one background job per case (core: ssr_bg); counters folded back on collection
ssr_wrapper_cases() {
# 1. the enumeration-failure rule dropped from certification -> when `go list` fails the expected set is empty and the run is certified clean
ssm list-failure-ignored 'suite_rc == 0 && suite_list_rc == 0 ))' 'suite_rc == 0 ))' healthy legacy 'GO_SHIM_FAIL_LIST=1' '' \
  race FAIL "could not enumerate" 0 PASS "race detector clean" 0
# 2. the fresh-run flag dropped (-count=1) -> a cached green result is served over a suite that is now red
ssm count-flag-dropped 'suite_flags=(-race -count=1)' 'suite_flags=(-race)' extstate legacy '' \
  '(cd "$xd" && env GOFLAGS= go test ./... -race >/dev/null 2>&1) && printf "red\n" > "$xd/state.txt"' \
  race FAIL "probe-owned" 0 PASS "race detector clean" 0
}
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/single-suite-run-core.sh"
ssr_wrapper_cases
if (( mfails != 0 )); then echo "single-suite-run-b-selftest: FAIL -- ${mfails} mutation case(s) not RED" >&2; exit 1; fi
echo "single-suite-run-b-selftest: PASS -- $((CASES+mred)) case(s) incl. ${mred} mutation case(s)"
