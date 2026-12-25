#!/usr/bin/env bash
# prepush-blind-property-selftest.sh -- p538 property: for a single-file edit the pre-push guard's OLD selection (77d2d54d, before the blind-suite rule) is a subset of the guard under test's selection.
# Real tables, a shared clone of HEAD; 8 files picked deterministically from 8 distinct areas (the first tracked file matching each pattern), 4 per script: this one runs the even-numbered
# areas, prepush-blind-property2-selftest.sh the odd ones (PART=2). Each edit plans twice (~3.4 s CPU each) so a part stays under 40 s CPU. GUARD=<file> swaps the guard under test.
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="${GUARD:-$root/scripts/prepush-guard.sh}"
PART="${PART:-1}"
[[ -f "$guard" ]] || { echo "FAIL: no guard at $guard" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-blindp.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
OLD=77d2d54d
if ! git -C "$root" cat-file -e "$OLD:scripts/prepush-guard.sh" 2>/dev/null; then echo "FAIL: old guard $OLD not in history (need fetch-depth 0)" >&2; exit 2; fi
git -C "$root" show "$OLD:scripts/prepush-guard.sh" > "$T/old-guard.sh"
# TEST ONLY (p739): a nested mutation run reuses the outer run's fixture clone (BLINDP_FIXTURE) and its ONE old-guard selection (BLINDP_OLDSEL), so a mutant costs one plan of its own
# shellcheck disable=SC2016  # the stub is program text
if [[ -n "${BLINDP_OLDSEL+x}" ]]; then printf '#!/usr/bin/env bash\ntr "," "\\n" <<<"$BLINDP_OLDSEL" | awk '"'"'$0 != "" { print "select\\tsuite\\t" $0 }'"'"'\n' > "$T/old-guard.sh"; fi
if [[ -n "${BLINDP_FIXTURE:-}" ]]; then R="$BLINDP_FIXTURE"; else R="$T/real"; git clone -q --shared "$root" "$R" || exit 2
  # pinned weights (not the live re-measured table): the guard defers suites by weight against the wall budget, so a re-weigh must not move the selection
  cp "$root/scripts/tests/fixtures/prepush-blind-weights.tsv" "$R/benchmarks/selftest-weights.tsv" || exit 2; git -C "$R" commit -q -am "pin weights" || exit 2; fi
cd "$R" || exit 2
rbase=$(git rev-parse HEAD)
# sel_of <path> <guard>...: edit one file, commit it once, plan with each guard, print the sorted comma-joined selected suites per guard
sel_of() {
  local f="$1" g out; shift
  printf '\n# touch %s\n' "$RANDOM" >> "$f"; git commit -q -am "touch $f" || { echo err; return; }
  for g in "$@"; do
    out="$(bash "$g" --base "$rbase" --head HEAD --plan 2>>"$T/err")"
    printf '%s\n' "$(awk -F'\t' '$1=="select"&&$2=="suite"{print $3}' <<<"$out" | sort | paste -sd, -)"
  done
  git reset -q --hard "$rbase"
}
subset_ok() { local o n; o=$(tr ',' '\n' <<<"$1" | sort -u); n=$(tr ',' '\n' <<<"$2" | sort -u); local m; m=$(awk -v n="$n" 'BEGIN { k = split(n, a, "\n"); for (i = 1; i <= k; i++) s[a[i]] = 1 } $0 != "" && !($0 in s)' <<<"$o"); if [[ -z "$m" ]]; then echo yes; else echo no; fi; }
# eight areas, one file each: the first tracked file matching the pattern
pats=('^scripts/[^/]*\.sh$' '^scripts/tests/[^/]*-selftest\.sh$' '^_shared/probes/' '^prod-new/modules/' '^prod-architect/' '^benchmarks/[^/]*\.tsv$' '^Makefile$' '^benchmarks/eval/corpus/')
files=(); i=0
for p in "${pats[@]}"; do
  if (( i % 2 == PART - 1 )); then f="$(git ls-files | grep -m1 -E "$p")"; [[ -n "$f" ]] && files+=("$f"); fi
  i=$((i + 1))
done
allfiles=("${files[@]}"); OLDS=()
[[ -n "${SELFTEST_MUTATIONS_ONLY:-}" && -z "${GUARD:-}" ]] && files=()   # TEST ONLY (p739): the mutation block alone, no main property loop
[[ -n "${BLINDP_PICK:-}" ]] && files=("${files[$BLINDP_PICK]}")   # TEST ONLY (p729): the nested mutation runs sample the one edit they are killed by
PROP=yes; NP=0
for f in "${files[@]}"; do
  NP=$((NP + 1))
  both="$(sel_of "$f" "$T/old-guard.sh" "$guard")"; o="$(sed -n 1p <<<"$both")"; n="$(sed -n 2p <<<"$both")"
  OLDS[NP]="$o"
  [[ "$(subset_ok "$o" "$n")" == yes ]] || { PROP=no; echo "  property broken for $f" >&2; }
done
# MUTATION CASES (p729): the selection rules of the guard are what this property gates. Each mutant is ONE planted change in its OWN copy of the guard, staged INSIDE its own
# fresh root (<tmp>/m-<name>.XXXXXX); the anchor must hit EXACTLY once, the copy must PARSE (bash -n), and a nested run of this property over it (GUARD=<copy>) must print EXACTLY
# the degraded outcome: rc 1, the property case FAILing with actual=no, the broken file named, "2 cases, 2 failed" (BLINDP_PICK=<k> samples the one edit that kills it: the cheap run).
# TEST ONLY: BLINDP_PICK=<k> samples only file k of the part, SELFTEST_MUTATIONS_ONLY=1 runs just this block. The nested run has GUARD set, so it skips this block. MUTANT_SET picks the mutants of this part.
mfails=0
# shellcheck disable=SC2016  # anchors are program text, not expansions
if [[ -z "${GUARD:-}" ]]; then
  mutant() { # name old new -> RED iff the nested property run over the mutated guard fails exactly as degraded
    local md out rc want red=0
    md="$(mktemp -d "$T/m-$1.XXXXXX")" || return 1
    if ! OLD="$2" NEW="$3" SRC="$guard" OUT="$md/guard.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(1)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))'; then echo "  FAIL [mutation $1 not RED]: the anchor did not hit exactly once" >&2; mfails=$((mfails + 1)); return 0; fi
    if cmp -s "$guard" "$md/guard.sh"; then echo "  FAIL [mutation $1 not RED]: the mutant is identical to the gate (a neuter)" >&2; mfails=$((mfails + 1)); return 0; fi
    # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
    if ! bash -n "$md/guard.sh" 2>/dev/null; then echo "  FAIL [mutation $1 not RED]: the mutant does not parse (a crash)" >&2; mfails=$((mfails + 1)); return 0; fi
    out="$(TMPDIR="$md" GUARD="$md/guard.sh" BLINDP_PICK="$mpick" BLINDP_FIXTURE="$R" BLINDP_OLDSEL="$mold" PART="$PART" bash "$root/scripts/tests/prepush-blind-property-selftest.sh" 2>&1)"; rc=$?
    want="$(printf '  FAIL %-84s expected=%s actual=%s' "property: old selection is a subset of the new one over 1 sampled single-file edits (part $PART)" yes no)"
    if [[ "$rc" == 1 && "$out" == *"$want"* && "$out" == *"  property broken for "* && "$out" == *"2 cases, 2 failed"* ]]; then red=1; fi
    CASES=$((CASES + 1))   # a mutant is a case of the summary line (the crash and neuter runs live in subshells and add none)
    if (( red )); then echo "MUTATION-RED: $1"; else echo "  FAIL [mutation $1 not RED]: rc=$rc want 1; out='${out:0:300}'" >&2; mfails=$((mfails + 1)); fi
  }
  # GUARD PROOF (p729): every mutant is also run as a CRASH (a syntax error planted on its own executable line) and as a NEUTER (replacement == original); neither may print MUTATION-RED,
  # each must be refused with this case's own FAIL line. Both runs are in command substitutions, so their refusals are consumed here and never counted as the suite's own failures.
  mcase() { # same arguments as mutant
    local o
    mutant "$@"
    o="$(mutant "$1" "$2" "$3"$'\n    @@@ ( syntax error' 2>&1)"
    [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; mfails=$((mfails + 1)); }
    o="$(mutant "$1" "$2" "$2" 2>&1)"
    [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; mfails=$((mfails + 1)); }
  }
  # the candidate list and the suite list are emptied: a macOS awk cannot take a multi-line -v, so the sample's subset test is only decisive over an EMPTY new selection; every mutant empties it
  if [[ "${MUTANT_SET:-1}" == 1 ]]; then mpick=1; else mpick=0; fi
  if [[ -n "${OLDS[mpick + 1]+x}" ]]; then mold="${OLDS[mpick + 1]}"; else mold="$(sel_of "${allfiles[mpick]}" "$T/old-guard.sh")"; fi   # the old selection of the sampled edit, planned ONCE
  if [[ "${MUTANT_SET:-1}" == 1 ]]; then
    mpick=1   # part 1: _shared/probes/<first> (its old selection is its probe row)
    # 1. the plan prints no selected suite (the select line's source is /dev/null) -> the new selection is empty, the old one is not
    mcase plan-selects-nothing '>> "$T/plan.out"; done < "$T/suites.run"' '>> "$T/plan.out"; done < /dev/null'
    # 2. the candidate list emptied right after it is assembled (rows, blind suites, changed selftests) -> nothing is selected
    mcase candidates-dropped '> "$T/cand.u"' '> "$T/cand.u"'$'\n'"  : > \"\$T/cand.u\""
  else
    mpick=0   # part 2: scripts/tests/<first>-selftest.sh (it selects itself)
    # 3. the suite list emptied before the plan reads it -> the plan selects no suite
    mcase suite-list-emptied 'nsuites=$(wc -l < "$T/suites.run" | tr -d '"' '"')' 'nsuites=$(wc -l < "$T/suites.run" | tr -d '"' '"')'$'\n'"  : > \"\$T/suites.run\"; nsuites=0"
    # 4. the candidate list emptied (as in 2, on the selftest edit of this part)
    mcase candidates-dropped '> "$T/cand.u"' '> "$T/cand.u"'$'\n'"  : > \"\$T/cand.u\""
  fi
  if [[ -n "${SELFTEST_MUTATIONS_ONLY:-}" ]]; then printf 'mutation cases: %s failed\n' "$mfails"; [[ "$mfails" == 0 ]]; exit; fi
fi
FAILED=$((FAILED + mfails))
check "property: old selection is a subset of the new one over $NP sampled single-file edits (part $PART)" yes "$PROP"
check "property sample for part $PART is 4 edits from 4 distinct areas" 4 "$NP"
printf '%s cases, %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
