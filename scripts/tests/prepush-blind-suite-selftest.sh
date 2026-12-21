#!/usr/bin/env bash
# prepush-blind-suite-selftest.sh -- the pre-push guard (and so land-lock.sh --refresh, whose stale list is the guard's `--list-stale`) selects every suite
# whose inputs the pushed diff touches: a file named in a MEASURED suite's suite-inputs row selects it, and a suite whose row is the unmeasured `.` with no guard-only
# row in prepush-extra-inputs.tsv (a BLIND suite: pinned-tool-lint-selftest, p538) is selected by any change instead of by none. The fixture is a scratch repo with the REAL guard
# and three tiny tables; GUARD=<file> swaps the guard (the mutation proof below drops the blind-suite rule and must turn the case RED).
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="${GUARD:-$root/scripts/prepush-guard.sh}"
[[ -f "$guard" ]] || { echo "FAIL: no guard at $guard" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-blind.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

A=scripts/tests/blind-selftest.sh; B=scripts/tests/extra-selftest.sh; M=scripts/tests/measured-selftest.sh
F="$T/repo"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts/tests benchmarks notes
cp "$guard" scripts/prepush-guard.sh
for s in "$A" "$B" "$M"; do : > "$s"; done
printf '# suite\tinputs\n%s\t.\n%s\t.\n%s\tscripts/measured.sh\ttool:bash\n' "$A" "$B" "$M" > benchmarks/suite-inputs.tsv
printf '# guard-only\n%s\tdata/extra\n' "$B" > benchmarks/prepush-extra-inputs.tsv
printf '%s\t5\n%s\t5\n%s\t5\n' "$A" "$B" "$M" > benchmarks/selftest-weights.tsv
echo x > notes/n.md; echo x > scripts/measured.sh; mkdir -p data/extra scripts/other; echo x > data/extra/f; echo x > scripts/other/o.sh
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)

# plan_has <path> <suite>: commit a change to the path, plan base..HEAD with the real guard, yes/no for the suite
plan_has() {
  echo "change $RANDOM" >> "$1"; git add -A && git commit -q -m "touch $1" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"
  if grep -qF "select	suite	$2	" <<<"$out"; then echo yes; else echo no; fi
  git reset -q --hard "$base"
}
check "a file named in a measured suite's inputs row selects that suite" yes "$(plan_has scripts/measured.sh "$M")"
check "control: a file outside every inputs row does not select the measured suite" no "$(plan_has scripts/other/o.sh "$M")"
check "a blind suite (row . and no guard-only row) is selected by a change to an unrelated script" yes "$(plan_has scripts/other/o.sh "$A")"
check "a blind suite is selected by a change to a table it may read" yes "$(plan_has benchmarks/selftest-weights.tsv "$A")"
check "control: a suite with a guard-only row keeps its row (an unrelated script does not select it)" no "$(plan_has scripts/other/o.sh "$B")"
check "a suite with a guard-only row is selected by its own input" yes "$(plan_has data/extra/f "$B")"
check "control: a notes-only push does not select the blind suite" no "$(plan_has notes/n.md "$A")"
out="$(bash scripts/prepush-guard.sh --base "$base" --head "$base" --plan 2>>"$T/err")"
if grep -qF "select	suite	" <<<"$out"; then r=yes; else r=no; fi
check "control: an empty diff selects no suite" no "$r"

# mutation proof: the guard without the blind-suite rule no longer selects the blind suite (the case above goes RED)
grep -v 'comm -23 "\$T/dot.suites" "\$T/extra.suites" >> "\$T/cand"' "$guard" > "$T/guard-mut.sh"
if cmp -s "$guard" "$T/guard-mut.sh"; then check "mutation: the blind-suite rule line is present in the guard under test" present absent
else
  cp scripts/prepush-guard.sh "$T/guard-real.sh"; cp "$T/guard-mut.sh" scripts/prepush-guard.sh
  check "mutation: without the blind-suite rule the blind suite is NOT selected (RED of the case above)" no "$(plan_has scripts/other/o.sh "$A")"
  cp "$T/guard-real.sh" scripts/prepush-guard.sh
fi
printf '%s cases, %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
