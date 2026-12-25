#!/usr/bin/env bash
# prepush-ci-suite-parity-selftest.sh -- the guard's local suite list (`prepush-guard.sh --plan` / `--list-stale`) is drawn from the SAME suite set CI runs
# (the rows of benchmarks/suite-inputs.tsv, what `evidence-record.sh --run selftests` enumerates). A vendored template copy of a selftest
# (prod-new/template/scripts/tests/*-selftest.sh) that is NOT a row is run by a generated service's OWN gates, never by CI; run in place in the unassembled
# template it fails on the placeholder module path (single-suite-run case R). Scratch repo with the REAL guard and the REAL tables, an empty file per suite.
# provenance: derived; invariant: the local stale list is a subset of the suites CI runs (a changed selftest outside suite-inputs.tsv is no suite)
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pg-parity.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-70s %s\n' "$1" "$3"; else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

TPL=prod-new/template/scripts/tests/single-suite-run-selftest.sh   # a template copy that is NOT a suite-inputs row
TPLROW=prod-new/template/scripts/tests/changed-line-coverage-selftest.sh   # a template copy that IS one (CI runs it)
grep -qF "$TPLROW" "$root/benchmarks/suite-inputs.tsv" || { echo "FAIL: $TPLROW is no row of suite-inputs.tsv: the control is gone" >&2; exit 2; }
if awk -F'\t' -v s="$TPL" '$1==s {f=1} END {exit !f}' "$root/benchmarks/suite-inputs.tsv"; then echo "FAIL: $TPL became a CI suite: pick another copy" >&2; exit 2; fi

F="$T/repo"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks
cp "${GUARD:-$root/scripts/prepush-guard.sh}" scripts/prepush-guard.sh
cp "$root/benchmarks/suite-inputs.tsv" "$root/benchmarks/prepush-extra-inputs.tsv" "$root/benchmarks/prepush-eval-weights.tsv" benchmarks/
cp "$root/scripts/tests/fixtures/prepush-blind-weights.tsv" benchmarks/selftest-weights.tsv || exit 2   # pinned (not the live re-measured table): the verdict must not move when a re-weigh does
mkdir -p benchmarks/eval/selftest.d benchmarks/eval/lib; cp "$root/benchmarks/eval/selftest.sh" benchmarks/eval/; cp "$root/benchmarks/eval/selftest.d/"*.sh benchmarks/eval/selftest.d/
{ grep -hv '^#' benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv | grep -v '^@' | cut -f1; } | sort -u | while IFS= read -r s; do
  [[ -n "$s" ]] || continue; mkdir -p "$(dirname "$s")"; : > "$s"; done
mkdir -p "$(dirname "$TPL")" prod-new/template/scripts; : > "$TPL"; echo x > prod-new/template/scripts/single-suite-run.sh
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)

# plan_of <guard> <path>...: commit a change to the paths, plan base..HEAD with that guard, print the selected suites (one per line)
plan_of() {
  local g="$1"; shift; local p
  for p in "$@"; do mkdir -p "$(dirname "$p")"; echo "change $RANDOM" >> "$p"; done
  git add -A && git commit -q -m touch || { echo err; return; }
  bash "$g" --base "$base" --head HEAD --plan 2>>"$T/err" | awk -F'\t' '$1=="select" && $2=="suite" {print $3}'
  git reset -q --hard "$base"
}
suites_in_table() { grep -hv '^#' benchmarks/suite-inputs.tsv | grep -v '^@' | cut -f1 | sort -u; }
outside_table() { local out="$1"; comm -23 <(sort -u <<<"$out" | sed '/^$/d') <(suites_in_table) | wc -l | tr -d ' '; }

# the template files a template change touches: the vendored copy, its script, the row copy
out="$(plan_of scripts/prepush-guard.sh "$TPL" prod-new/template/scripts/single-suite-run.sh "$TPLROW")"
check "a template diff: every selected suite is a row of suite-inputs.tsv (the set CI runs)" "0" "$(outside_table "$out")"
check "a template diff: the vendored single-suite-run copy (no row) is never listed" "0" "$(grep -cxF "$TPL" <<<"$out")"
check "control: a template copy that IS a row is still listed when changed" "1" "$(grep -cxF "$TPLROW" <<<"$out")"
out2="$(plan_of scripts/prepush-guard.sh "$TPL")"
check "the vendored copy changed ALONE selects no suite outside the table" "0" "$(outside_table "$out2")"
out3="$(plan_of scripts/prepush-guard.sh _shared/probes/single-suite-run-a-selftest.sh)"
check "control: a changed CI wrapper (a row) is listed" "1" "$(grep -cxF _shared/probes/single-suite-run-a-selftest.sh <<<"$out3")"

# mutation: without the template-copy filter (every changed *-selftest.sh is a candidate) lists the template copy
sed 's#if \[\[ "$f" == prod-new/template/\* \]\] && ! awk [^;]*; then continue; fi; ##' scripts/prepush-guard.sh > "$T/mutant.sh"
if cmp -s scripts/prepush-guard.sh "$T/mutant.sh"; then echo "FAIL: the mutation did not apply (the guard's filter moved)" >&2; exit 2; fi
out4="$(plan_of "$T/mutant.sh" "$TPL")"
check "mutation: without the suite-inputs filter the template copy IS listed (the filter is what drops it)" "1" "$(grep -cxF "$TPL" <<<"$out4")"

echo "prepush-ci-suite-parity-selftest: $((CASES - FAILED))/$CASES ok"
[[ $FAILED -eq 0 ]] || exit 1
