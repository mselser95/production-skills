#!/usr/bin/env bash
# prepush-budget-selftest.sh -- the pre-push guard's per-push wall budget (PREPUSH_WALL_BUDGET): ranked selection, loud deferral, catchers kept.
# Fixture repo with a fixture table of suites (weights chosen so the budget binds); a second block replays the REAL catcher / suite tables
# against the 5 real faults of notes/papers/2026-12-12-prepush-selection-recall.md. GUARD=<file> / CATCHERS_TSV=<file> swap the script / table
# for a mutation proof (a guard that ignores the budget, or says nothing when it defers, is RED).
# provenance: candidate; ttl: 2027-03-31; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="${GUARD:-$root/scripts/prepush-guard.sh}"
catchers="${CATCHERS_TSV:-$root/benchmarks/prepush-extra-inputs.tsv}"
[[ -f "$guard" && -f "$catchers" ]] || { echo "FAIL: missing guard or catcher table" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-budget.XXXXXX")" || exit 2
# hermetic: the guard's red-master check must never read live master state; a green stub (real exit contract) is what it sees. A selftest that tests the check itself lives in prepush-guard-selftest.sh.
printf '#!/usr/bin/env bash\necho success\nexit 0\n' > "$T/ci-green.sh"; export PREPUSH_CI_STATUS="$T/ci-green.sh" # MUT:hermetic
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
count() { grep -cE "$2" "$1" || true; }

# ---- block 1: fixture tables --------------------------------------------------------------------------------------------------------
F="$T/f"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks src
cp "$guard" scripts/prepush-guard.sh
{ for i in 1 2 3 4 5 6 7 8 9 10; do printf 's/n%s-selftest.sh\t30\n' "$i"; done
  printf 's/k-selftest.sh\t40\ns/z-selftest.sh\t70\ns/q-selftest.sh\t30\n'; } > benchmarks/selftest-weights.tsv
{ for i in 1 2 3 4 5 6 7 8 9 10; do printf 's/n%s-selftest.sh\tsrc\n' "$i"; done
  printf 's/k-selftest.sh\tsrc\ns/z-selftest.sh\tsrc\ns/q-selftest.sh\tsrc\n'; } > benchmarks/suite-inputs.tsv
printf '@catcher\ts/k-selftest.sh\tfixture catcher\n@catcher\ts/z-selftest.sh\tfixture catcher over the budget alone\n' > benchmarks/prepush-extra-inputs.tsv
printf 's/q-selftest.sh\ttouch quick.mark\t3\n' > benchmarks/prepush-quick.tsv
mkdir -p s; for f in n1 n2 n3 n4 n5 n6 n7 n8 n9 n10 k z q; do printf '#!/usr/bin/env bash\nexit 0\n' > "s/$f-selftest.sh"; done
echo a > src/a; git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)
echo b >> src/a; git add -A && git commit -q -m touch || exit 2
plan() { PREPUSH_WALL_BUDGET="${1:-}" bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>&1; }
[[ -z "${1:-}" ]] || true
plan 60 > "$T/p60"; plan 10 > "$T/p10"; plan 1000 > "$T/p1000"
check "budget 60: the catchers and the cheapest-first rest are selected, the rest deferred (3 + ...)" "yes yes" "$(grep -q 'select	suite	s/k-selftest.sh' "$T/p60" && echo yes) $(grep -q 'select	suite	s/z-selftest.sh' "$T/p60" && echo yes)"
check "budget 60: the selected suites' estimated wall fits the budget (non-catchers selected: at most 5)" "yes" "$([[ "$(count "$T/p60" 'select	suite	s/(n|q)')" -le 5 ]] && echo yes)"
check "budget 60: at least one suite is deferred, each with its estimate and 'CI runs it'" "yes" "$([[ "$(count "$T/p60" '^defer	suite	s/n.*	30	CI runs it')" -ge 1 ]] && echo yes)"
check "budget 60: selected + deferred = every candidate (nothing silently dropped)" "13" "$(( $(count "$T/p60" '^(select|defer)	suite	') ))"
check "budget 60: z (70 s, over the budget by itself) is a catcher: kept, and a note says why" "yes" "$(grep -q 'note	suite	s/z-selftest.sh	70	over the 60s wall budget by itself, runs anyway: caught real faults: fixture catcher over' "$T/p60" && echo yes)"
check "budget 10: every catcher still selected, every non-catcher deferred" "2 0 11" "$(count "$T/p10" '^select	suite	s/[kz]-') $(count "$T/p10" '^select	suite	s/[nq]') $(count "$T/p10" '^defer	suite	')"
check "budget 1000: nothing deferred" "0" "$(count "$T/p1000" '^defer	')"
# a real (non-plan) run: deferral printed by name with its estimate, quick part runs, exit allowed
PREPUSH_WALL_BUDGET=60 PREPUSH_SUITE_BUDGET=1000 bash scripts/prepush-guard.sh --base "$base" --head HEAD > "$T/run.out" 2>&1; echo $? > "$T/run.rc"
check "run: exit 0 (deferral is not a block)" "0" "$(cat "$T/run.rc")"
check "run: prints 'deferred: <suite> (est 30 s) — CI runs it' for a deferred suite" "yes" "$(grep -qE 'deferred: s/(n[0-9]+|q)-selftest.sh \(est 30 s\) — CI runs it' "$T/run.out" && echo yes)"
check "run: prints why z runs although over the budget by itself" "yes" "$(grep -q 'running s/z-selftest.sh (est 70s) although over the 60s wall budget by itself' "$T/run.out" && echo yes)"
check "run: a catcher is executed (ok line), a deferred suite is not" "yes" "$(grep -q 'ok   s/k-selftest.sh' "$T/run.out" && ! grep -qE 'ok   s/n10-selftest.sh' "$T/run.out" && echo yes)"
PREPUSH_WALL_BUDGET=10 PREPUSH_SUITE_BUDGET=1000 bash scripts/prepush-guard.sh --base "$base" --head HEAD > "$T/run10.out" 2>&1
check "run budget 10: q is deferred and its quick part ran (job quick-q-selftest ok)" "yes yes" "$(grep -q 'deferred: s/q-selftest.sh (est 30 s) — CI runs it -- its quick part ran' "$T/run10.out" && echo yes) $(grep -q 'ok    quick-q-selftest' "$T/run10.out" && echo yes)"

# ---- block 2: the REAL tables against the real faults ------------------------------------------------------------------------------------
R="$T/r"; git init -q -b master "$R" || exit 2
cd "$R" || exit 2
mkdir -p scripts benchmarks notes
cp "$guard" scripts/prepush-guard.sh
cp "$root/benchmarks/suite-inputs.tsv" benchmarks/
cp "$root/scripts/tests/fixtures/prepush-blind-weights.tsv" benchmarks/selftest-weights.tsv || exit 2   # pinned (not the live re-measured table): the verdict must not move when a re-weigh does
cp "$catchers" benchmarks/prepush-extra-inputs.tsv
{ grep -hv '^#' benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv | grep -v '^@' | cut -f1; } | sort -u | awk 'NF' > "$T/files.lst"
awk -F/ 'NF>1 {sub(/\/[^\/]*$/, ""); print}' "$T/files.lst" | sort -u | xargs mkdir -p   # one pass, not a fork per file (was :66-67)
xargs touch < "$T/files.lst"
echo x > notes/n.md; git add -A && git commit -q -m base || exit 2
rbase=$(git rev-parse HEAD)
# every path of the 5 replayed faults, plus a crowd of other inputs, in ONE push: the budget must bind and still keep each catcher
touch_all() { for p in "$@"; do mkdir -p "$(dirname "$p")"; echo "c $RANDOM" >> "$p"; done; git add -A; git commit -q -m crowd; }
touch_all .github/workflows/pr.yaml prod-new/template/.github/workflows/pr.yaml prod-new/template/Makefile benchmarks/selftest-weights.tsv prod-new/template/scripts/y.sh \
  prod-new/modules/service-java/x prod-new/modules/service-kotlin/x prod-new/modules/service-scala/x prod-new/modules/service-php/x prod-new/modules/monorepo-root/x \
  prod-new/modules/design-system/x prod-new/modules/service-node/x scripts/assemble.py scripts/integration-train.py prod-new/modules/db-postgres/x
bash scripts/prepush-guard.sh --plan --base "$rbase" --head HEAD > "$T/real.plan" 2>&1
for s in scripts/tests/pr-workflow-graph-selftest.sh scripts/tests/monorepo-root-ci-selftest.sh _shared/probes/acceptance-audit-selftest.sh prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh; do
  check "real crowd push: catcher $(basename "$s") stays selected" yes "$(grep -qF "select	suite	$s	" "$T/real.plan" && echo yes)"
done
check "real crowd push: catcher template-vendored-list-selftest stays selected (88bfeea4 class)" yes "$(grep -qF 'select	suite	scripts/tests/template-vendored-list-selftest.sh	' "$T/real.plan" && echo yes)"
check "real crowd push: non-catchers ARE deferred, each printed as a defer line" yes "$([[ "$(count "$T/real.plan" '^defer	suite	')" -ge 3 ]] && echo yes)"
check "real crowd push: the plan's non-catcher selection fits the 60 s wall budget" yes "$(awk -F'\t' '$1=="select"&&$2=="suite"{print $3 "\t" $4}' "$T/real.plan" | while IFS=$'\t' read -r s w; do
  grep -qF "@catcher	$s" benchmarks/prepush-extra-inputs.tsv || echo "$w"; done | awk '{t+=$1; if($1>m)m=$1} END {e=int((t+3)/4); print ((e<=60||m>60)?"yes":"no")}')"
# ---- block 3: eval legs under the same budget (p84): catchers = a leg owning a touched group directly; shared-file legs deferred beyond the budget ----
# A synthetic commit (git commit-tree on a private index: the working tree is never touched) on top of the REAL repo's HEAD.
cd "$root" || exit 2
evprobe() { # <file>... -> sha of a commit that appends a line to each (its own index file: probes may run side by side)
  local ix b t f bl; ix=$(mktemp "$T/ev.idx.XXXXXX") || return 1; rm -f "$ix"; b=$(git rev-parse HEAD)
  GIT_INDEX_FILE="$ix" git read-tree "$b" || return 1
  for f in "$@"; do bl=$( { git show "$b:$f"; echo "# x"; } | git hash-object -w --stdin); GIT_INDEX_FILE="$ix" git update-index --cacheinfo "100644,$bl,$f"; done
  t=$(GIT_INDEX_FILE="$ix" git write-tree); git commit-tree "$t" -p "$b" -m probe; rm -f "$ix"
}
evsel() { awk -F'\t' '$1=="select"&&$2=="eval"{s+=$4; if($4>m)m=$4; n++} END {e=int((s+2)/3); if(m>e)e=m; print n+0, e+0}' "$1"; }
nparts=$(bash benchmarks/eval/selftest.sh --parts | wc -w | tr -d ' ')   # computed once
h1=$(evprobe benchmarks/eval/selftest.sh); h2=$(evprobe benchmarks/eval/selftest.d/01-lib-lint.sh); h3=$(evprobe benchmarks/eval/lint.sh)
# the five independent --plan runs (~6 s each) side by side, at most 4 wide; every job has its own output and rc file, every rc is checked
evbase=$(git rev-parse HEAD); export guard evbase T
printf '%s\n' "ev1 60 $h1" "ev2 60 $h2" "ev3 1 $h1" "ev4 1 $h2" "ev5 60 $h3" \
  | xargs -P 4 -L 1 bash -c 'PREPUSH_WALL_BUDGET=$1 bash "$guard" --plan --base "$evbase" --head "$2" > "$T/$0" 2>&1; echo $? > "$T/$0.rc"'
for j in ev1 ev2 ev3 ev4 ev5; do [[ "$(cat "$T/$j.rc" 2>/dev/null)" == 0 ]] || { echo "  FAIL eval plan job $j: rc=$(cat "$T/$j.rc" 2>/dev/null) (see below)" >&2; head -n 5 "$T/$j" >&2; FAILED=$((FAILED + 1)); }; done
read -r n1 e1 <<< "$(evsel "$T/ev1")"
check "eval: a push touching only selftest.sh keeps at most the budget's worth of legs (estimated wall <= 60 s)" yes "$([[ "$e1" -le 60 && "$n1" -ge 1 ]] && echo yes)"
check "eval: ... and defers the other legs, each with its estimate and 'CI runs it'" yes "$([[ "$(count "$T/ev1" '^defer	eval	[a-z0-9]+	[0-9]+	CI runs it')" -ge 3 ]] && echo yes)"
check "eval: ... selected + deferred = every part of selftest.sh (nothing silently dropped)" "$nparts" "$(count "$T/ev1" '^(select|defer)	eval	')"
check "eval: a push touching a group's own file (01-lib-lint.sh, the ecc9bdb7 replay) runs the owning leg as a catcher: core" "1 0" "$(count "$T/ev2" '^select	eval	core	') $(count "$T/ev2" '^defer	eval	')"
check "eval: budget 1 with only shared-file legs: every leg deferred, none selected" "0 $nparts" "$(count "$T/ev3" '^select	eval	') $(count "$T/ev3" '^defer	eval	')"
check "eval: budget 1 never defers a catcher (core still selected)" "1" "$(count "$T/ev4" '^select	eval	core	')"
check "eval: lint.sh selects only the legs that run it (not all 9 parts)" yes "$([[ "$(count "$T/ev5" '^(select|defer)	eval	')" -lt $nparts && "$(count "$T/ev5" '^(select|defer)	eval	')" -ge 1 ]] && echo yes)"
# A real (non-plan) run of the guard at budget 1 over a FIXTURE repo (its own copy of the guard, a stub eval harness that records any leg it is asked to
# run): the property is the guard's budget/deferral behaviour for the legs, which does not depend on which real suites a libtests.sh push also selects
# (running those took 150-250 s). Shared-file legs only (an @refs row hit by lib/libtests.sh): every one must be deferred by name, and none may run.
E="$T/e"; git init -q -b master "$E" || exit 2
( cd "$E" && mkdir -p scripts benchmarks/eval/lib && cp "$guard" scripts/prepush-guard.sh \
  && printf '#!/usr/bin/env bash\ncase "${1:-}" in --parts) echo "core a b c d" ;; --part-of) echo core ;; *) echo "$1" >> "$EVMARK" ;; esac\nexit 0\n' > benchmarks/eval/selftest.sh \
  && printf '@eval\t@refs\tbenchmarks/eval/lib\n' > benchmarks/prepush-extra-inputs.tsv && echo a > benchmarks/eval/lib/libtests.sh \
  && git add -A && git commit -q -m base && echo b >> benchmarks/eval/lib/libtests.sh && git add -A && git commit -q -m touch ) || exit 2
EVMARK="$T/ev.ran"; export EVMARK
( cd "$E" && PREPUSH_IN_WT=1 PREPUSH_WALL_BUDGET=1 bash scripts/prepush-guard.sh --base HEAD~1 --head HEAD ) > "$T/ev6" 2>&1
check "eval run: a deferred leg is printed 'deferred: eval leg <part> (est N s) — CI runs it' and its leg does not run" "yes yes" "$(grep -qE 'deferred: eval leg [a-z0-9]+ \(est [0-9]+ s\) — CI runs it' "$T/ev6" && echo yes) $(evo="$(grep '^prepush-guard: ok\|^ok ' "$T/ev6" || true)"; ! grep -qE 'eval leg [a-z0-9]+ \(' <<<"$evo" && [[ ! -e "$EVMARK" ]] && echo yes)"
# ---- block 3: MUTATION PROOFS (p758) ------------------------------------------------------------------------------------------------------
# A planted change to the budget selection in scripts/prepush-guard.sh must change the plan. Each mutant lives in its own fresh scratch-directory root, is
# INSERT-ONLY in this suite (the guard's line is replaced only inside the mutant copy) and goes through the shared lib (anchor exactly once, not
# identical, not a duplicate, parses). Each is also offered as a CRASH (a syntax error planted on its own line) and as a NEUTER (replacement == original):
# the lib must REFUSE both, so neither can print MUTATION-RED.
# shellcheck source=lib/mutant.sh
source "$root/scripts/tests/lib/mutant.sh"
mut_init || exit 2
scn_budget() { # SCRIPT: fixture h (200 s, over PREPUSH_SUITE_BUDGET, not a catcher), c (40 s catcher), n1 n2 (30 s); wall budget 10; print the plan's selected and deferred suites
  local sc=$1 d; d=$(mktemp -d "$T/mm.XXXXXX") || return 99
  ( cd "$d" && git init -q -b master . && mkdir -p scripts benchmarks src s && cp "$sc" scripts/prepush-guard.sh \
    && printf 's/h-selftest.sh\t200\ns/c-selftest.sh\t40\ns/n1-selftest.sh\t30\ns/n2-selftest.sh\t30\n' > benchmarks/selftest-weights.tsv \
    && printf 's/h-selftest.sh\tsrc\ns/c-selftest.sh\tsrc\ns/n1-selftest.sh\tsrc\ns/n2-selftest.sh\tsrc\n' > benchmarks/suite-inputs.tsv \
    && printf '@catcher\ts/c-selftest.sh\tfixture catcher\n' > benchmarks/prepush-extra-inputs.tsv \
    && for f in h c n1 n2; do printf '#!/usr/bin/env bash\nexit 0\n' > "s/$f-selftest.sh"; done && echo a > src/a && git add -A && git commit -q -m base \
    && b=$(git rev-parse HEAD) && echo b >> src/a && git add -A && git commit -q -m touch \
    && PREPUSH_WALL_BUDGET=10 PREPUSH_SUITE_BUDGET=120 bash scripts/prepush-guard.sh --base "$b" --head HEAD --plan > plan.out 2>&1 \
    && printf 'sel=[%s] def=[%s]\n' "$(awk -F'\t' '$1=="select" && $2=="suite" {sub(/^s\//,"",$3); sub(/-selftest.sh$/,"",$3); print $3}' plan.out | sort | paste -sd, -)" \
      "$(awk -F'\t' '$1=="defer" && $2=="suite" {sub(/^s\//,"",$3); sub(/-selftest.sh$/,"",$3); print $3}' plan.out | sort | paste -sd, -)" )
}
mcase() { # NAME ANCHOR REPLACEMENT WANT_TEXT: the proof, its crash, its neuter
  local name=$1 a=$2 r=$3 wt=$4 d
  d=$(mktemp -d "$T/mp.XXXXXX") || exit 2
  CASES=$((CASES + 1))
  if mut_make "$guard" "$d/prepush-guard.sh" "$a" "$r"; then
    mut_expect "$name" 0 "$wt" -- scn_budget "$d/prepush-guard.sh" || FAILED=$((FAILED + 1))
  else FAILED=$((FAILED + 1)); fi
  d=$(mktemp -d "$T/mc.XXXXXX") || exit 2
  check "mutation $name: the CRASH variant (syntax error planted) is refused, never RED" refused "$(mut_make "$guard" "$d/prepush-guard.sh" "$a" "$r"$'\n@@@ ( syntax error' >/dev/null 2>&1 && echo made || echo refused)"
  d=$(mktemp -d "$T/mn.XXXXXX") || exit 2
  check "mutation $name: the NEUTER variant (replacement == original) is refused, never RED" refused "$(mut_make "$guard" "$d/prepush-guard.sh" "$a" "$a" >/dev/null 2>&1 && echo made || echo refused)"
}
ctl=$(scn_budget "$guard"); check "control, the real guard: the heavy suite and the catcher run, the other two are deferred" "sel=[c,h] def=[n1,n2]" "$ctl"
# 1. a heavy suite no longer tier 0 -> it is deferred like any other suite
mcase heavy-not-tier-zero 'elif (( w > ${PREPUSH_SUITE_BUDGET:-120} )); then' 'elif false; then' 'sel=[c] def=[h,n1,n2]'
# 2. the budget awk never defers -> every suite runs (the budget awk gets an unbounded budget)
mcase budget-never-defers 'wbudget=${PREPUSH_WALL_BUDGET:-60}' 'wbudget=${PREPUSH_WALL_BUDGET:-60}; wbudget=100000' 'sel=[c,h,n1,n2] def=[]'
# 3. a catcher row no longer pins its suite -> the catcher is deferred under the budget
mcase catcher-not-tier-zero 'elif [[ -n "$r" ]]; then' 'elif false; then' 'sel=[h] def=[c,n1,n2]'
mut_cleanup
printf 'prepush-budget selftest: %s case(s), %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
