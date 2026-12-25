#!/usr/bin/env bash
# prepush-extra-inputs-replay-selftest.sh -- the guard-only input rows of benchmarks/prepush-extra-inputs.tsv still SELECT the suite that failed on master
# when the fault's own input path changes. Each case commits ONE path of a real fault commit into a scratch repo that holds the REAL guard, the REAL
# tsv rows (EXTRA_TSV=<file> swaps the extra rows: a mutation proof drops one) and an empty file per suite the tables name, then reads
# `prepush-guard.sh --plan`. A control (a notes file) selects none of them, so a RED is the row's absence, not a broken fixture.
# provenance: candidate; ttl: 2027-03-12; pinning: true
# Replayed faults: ecc9bdb7 (eval harness leg `core`: a BSD-only `stat -f` in selftest.d/01-lib-lint.sh; the `@eval` rows, p71), f2df7fb9 (pr.yaml, pr-workflow-graph), 2e14680b (prod-new/template pr.yaml, monorepo-root-ci), 88bfeea4 / 0ee04062 (template Makefile).
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
extra="${EXTRA_TSV:-$root/benchmarks/prepush-extra-inputs.tsv}"
[[ -f "$extra" ]] || { echo "FAIL: no extra-inputs table at $extra" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-replay.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-70s %s\n' "$1" "$3"; else printf '  FAIL %-70s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

F="$T/repo"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks
cp "${GUARD:-$root/scripts/prepush-guard.sh}" scripts/prepush-guard.sh
cp "$extra" benchmarks/prepush-extra-inputs.tsv
cp "$root/benchmarks/suite-inputs.tsv" "$root/benchmarks/prepush-eval-weights.tsv" benchmarks/
cp "$root/scripts/tests/fixtures/prepush-blind-weights.tsv" benchmarks/selftest-weights.tsv || exit 2   # pinned (not the live re-measured table): the verdict must not move when a re-weigh does
# the REAL eval harness entry and parts: the guard derives which leg owns a changed file from them (selftest.sh --part-of, `if own`/`if owned`)
mkdir -p benchmarks/eval/selftest.d benchmarks/eval/lib; cp "$root/benchmarks/eval/selftest.sh" benchmarks/eval/; cp "$root/benchmarks/eval/selftest.d/"*.sh benchmarks/eval/selftest.d/
# one empty file per suite any table names, so the guard (which skips a suite that is not a file) can select it
{ grep -hv '^#' benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv | grep -v '^@' | cut -f1; } | sort -u | while IFS= read -r s; do
  [[ -n "$s" ]] || continue; mkdir -p "$(dirname "$s")"; : > "$s"; done
mkdir -p notes; echo x > notes/n.md
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)

# plan_has <commit-path> <suite>: commit a change to the path, plan base..HEAD, say yes/no for the suite
plan_has() {
  mkdir -p "$(dirname "$1")"; echo "change $RANDOM" >> "$1"; git add -A && git commit -q -m "touch $1" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"   # captured whole: grep -q under pipefail would SIGPIPE the guard
  if grep -qF "select	suite	$2	" <<<"$out"; then echo yes; else echo no; fi
  git reset -q --hard "$base"
}
check "f2df7fb9: .github/workflows/pr.yaml selects pr-workflow-graph" yes "$(plan_has .github/workflows/pr.yaml scripts/tests/pr-workflow-graph-selftest.sh)"
check "2e14680b: prod-new/template pr.yaml selects monorepo-root-ci" yes "$(plan_has prod-new/template/.github/workflows/pr.yaml scripts/tests/monorepo-root-ci-selftest.sh)"
check "0ee04062: prod-new/template/Makefile selects monorepo-root-ci" yes "$(plan_has prod-new/template/Makefile scripts/tests/monorepo-root-ci-selftest.sh)"
check "88bfeea4: prod-new/template/Makefile selects acceptance-audit" yes "$(plan_has prod-new/template/Makefile _shared/probes/acceptance-audit-selftest.sh)"
check "control: a notes file selects no monorepo-root-ci" no "$(plan_has notes/n.md scripts/tests/monorepo-root-ci-selftest.sh)"
check "control: a notes file selects no pr-workflow-graph" no "$(plan_has notes/n.md scripts/tests/pr-workflow-graph-selftest.sh)"

# plan_eval <path>: commit a change to the path, the eval legs the plan selects (sorted, space-joined; `none` when no leg)
plan_eval() {
  mkdir -p "$(dirname "$1")"; echo "# change $RANDOM" >> "$1"; git add -A && git commit -q -m "touch $1" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"
  local legs; legs="$(grep -F "select	eval	" <<<"$out" | cut -f3 | sort | tr '\n' ' ' | sed 's/ $//')"
  echo "${legs:-none}"
  git reset -q --hard "$base"
}
# plan_eval_all <path>: the legs the plan selects OR defers to CI (p84: shared-file legs beyond the wall budget are deferred, never dropped)
plan_eval_all() {
  mkdir -p "$(dirname "$1")"; echo "# change $RANDOM" >> "$1"; git add -A && git commit -q -m "touch $1" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"
  local legs; legs="$(grep -E "^(select|defer)	eval	" <<<"$out" | cut -f3 | sort | tr '\n' ' ' | sed 's/ $//')"
  echo "${legs:-none}"
  git reset -q --hard "$base"
}
ALLP="$(bash benchmarks/eval/selftest.sh --parts | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')"
check "ecc9bdb7: selftest.d/01-lib-lint.sh (case 7ev1, group g1) selects exactly leg core" core "$(plan_eval benchmarks/eval/selftest.d/01-lib-lint.sh)"
check "ecc9bdb7: selftest.d/g18-g21.sh selects the legs owning g18 g19 g21 (rows, adapters2)" "adapters2 rows" "$(plan_eval benchmarks/eval/selftest.d/g18-g21.sh)"
check "selftest.d/g24.sh selects its owner only (core)" core "$(plan_eval benchmarks/eval/selftest.d/g24.sh)"
check "selftest.d/kp-units.sh (sourced by every part, no group) selects or defers every leg (none dropped)" "$ALLP" "$(plan_eval_all benchmarks/eval/selftest.d/kp-units.sh)"
check "selftest.sh itself selects or defers every leg (none dropped)" "$ALLP" "$(plan_eval_all benchmarks/eval/selftest.sh)"
check "ecc9bdb7: eval/lint.sh (the other file it touched; selftest.sh calls it) selects or defers exactly the legs that run it (adapters adapters2 core rows)" "adapters adapters2 core rows" "$(plan_eval_all benchmarks/eval/lint.sh)"
check "an eval lib file no part mentions selects or defers every leg, fail closed (none dropped)" "$ALLP" "$(plan_eval_all benchmarks/eval/lib/zz-unreferenced.py)"
check "control: a notes file selects no eval leg" none "$(plan_eval notes/n.md)"
# a row naming a part selftest.sh does not list refuses the push (exit 2): a mapping that selects nothing is the silent failure
printf '@eval\tnopart\tnotes\n' >> benchmarks/prepush-extra-inputs.tsv; echo c >> notes/n.md; git add -A; git commit -q -m ghost
ghost_out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>&1)"; ghost_rc=$?
check "an @eval row naming a part selftest.sh --parts does not list: refused, exit 2, says so" "2 yes" "$ghost_rc $(grep -q 'is not a part of benchmarks/eval/selftest.sh' <<<"$ghost_out" && echo yes || echo no)"
git reset -q --hard "$base"
parts_w="$(bash benchmarks/eval/selftest.sh --parts | tr ' ' '\n' | while read -r p; do awk -F'\t' -v p="$p" '$1==p && $2+0>0 {print $1}' benchmarks/prepush-eval-weights.tsv; done | tr '\n' ' ' | sed 's/ $//')"
check "benchmarks/prepush-eval-weights.tsv has a positive row for every part of selftest.sh --parts" "$(bash benchmarks/eval/selftest.sh --parts)" "$parts_w"

# ---- MUTATION PROOFS (p758) ---------------------------------------------------------------------------------------------------------------
# A planted change to how scripts/prepush-guard.sh reads the extra-inputs table must change the plan. Each mutant lives in its own fresh scratch-directory root, is
# INSERT-ONLY in this suite (the guard's line is replaced only inside the mutant copy) and goes through the shared lib (anchor exactly once, not
# identical, not a duplicate, parses). Each is also offered as a CRASH (a syntax error planted on its own line) and as a NEUTER (replacement == original):
# the lib must REFUSE both, so neither can print MUTATION-RED.
# shellcheck source=lib/mutant.sh
source "$root/scripts/tests/lib/mutant.sh"
mut_init || exit 2
guard_real="$root/scripts/prepush-guard.sh"
scn_extra() { # SCRIPT PATH: fixture x (reads src/, suite-inputs) and y (guard-only row `extra/`, extra-inputs); change PATH, print the suites the plan selects
  local sc=$1 ch=$2 d; d=$(mktemp -d "$T/mm.XXXXXX") || return 99
  ( cd "$d" && git init -q -b master . && mkdir -p scripts benchmarks src extra notes s && cp "$sc" scripts/prepush-guard.sh \
    && printf 's/x-selftest.sh\t30\ns/y-selftest.sh\t30\n' > benchmarks/selftest-weights.tsv \
    && printf 's/x-selftest.sh\tsrc\n' > benchmarks/suite-inputs.tsv && printf 's/y-selftest.sh\textra\n' > benchmarks/prepush-extra-inputs.tsv \
    && for f in x y; do printf '#!/usr/bin/env bash\nexit 0\n' > "s/$f-selftest.sh"; done && echo a > src/a && echo a > extra/a && echo a > notes/n.md \
    && git add -A && git commit -q -m base && b=$(git rev-parse HEAD) && echo b >> "$ch" && git add -A && git commit -q -m touch \
    && PREPUSH_WALL_BUDGET=1000 bash scripts/prepush-guard.sh --base "$b" --head HEAD --plan > plan.out 2>&1 \
    && printf 'sel=[%s]\n' "$(awk -F'\t' '$1=="select" && $2=="suite" {sub(/^s\//,"",$3); sub(/-selftest.sh$/,"",$3); print $3}' plan.out | sort | paste -sd, -)" )
}
mcase() { # NAME ANCHOR REPLACEMENT WANT_TEXT CHANGED_PATH: the proof, its crash, its neuter
  local name=$1 a=$2 r=$3 wt=$4 ch=$5 d
  d=$(mktemp -d "$T/mp.XXXXXX") || exit 2
  CASES=$((CASES + 1))
  if mut_make "$guard_real" "$d/prepush-guard.sh" "$a" "$r"; then
    mut_expect "$name" 0 "$wt" -- scn_extra "$d/prepush-guard.sh" "$ch" || FAILED=$((FAILED + 1))
  else FAILED=$((FAILED + 1)); fi
  d=$(mktemp -d "$T/mc.XXXXXX") || exit 2
  check "mutation $name: the CRASH variant (syntax error planted) is refused, never RED" refused "$(mut_make "$guard_real" "$d/prepush-guard.sh" "$a" "$r"$'\n@@@ ( syntax error' >/dev/null 2>&1 && echo made || echo refused)"
  d=$(mktemp -d "$T/mn.XXXXXX") || exit 2
  check "mutation $name: the NEUTER variant (replacement == original) is refused, never RED" refused "$(mut_make "$guard_real" "$d/prepush-guard.sh" "$a" "$a" >/dev/null 2>&1 && echo made || echo refused)"
}
check "control, the real guard: a change under extra/ selects only the guard-only suite y" "sel=[y]" "$(scn_extra "$guard_real" extra/a)"
check "control, the real guard: a notes-only change selects nothing" "sel=[]" "$(scn_extra "$guard_real" notes/n.md)"
# 1. the extra-inputs table is no longer read -> the guard-only suite is never selected by its own input
mcase extra-table-not-read 'for tsv in benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv; do' 'for tsv in benchmarks/suite-inputs.tsv; do' 'sel=[]' extra/a
# 2. the changed-path test always selects -> an unrelated notes change selects every row
mcase always-select 'git diff --quiet "$base" "$head" -- "$@" 2>/dev/null ||' 'git diff --quiet "$base" "$head" -- "$@" 2>/dev/null && false ||' 'sel=[x,y]' notes/n.md
mut_cleanup
[[ -s "$T/err" ]] && head -5 "$T/err" >&2
printf 'prepush-extra-inputs-replay selftest: %s case(s), %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
