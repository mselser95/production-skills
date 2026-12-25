#!/usr/bin/env bash
# prepush-checkfast-selection-selftest.sh -- the pre-push guard SELECTS every gate of `make check-fast` when a pushed diff touches a path that gate reads.
# Replayed fault (2026-12-14): three pushes changed prod-architect/cards/**, prod-architect/references/** and the card index; the guard never selected
# card-coverage and, on the first two, not skill-audit; both gates are in check-fast and both went red on master (cc66d07a: 4 uncovered sources; 215b7ac5:
# sources.tsv orphan-ref); a third red (dac97f86, rules-current) came from a script docs/RULES.md names, which no row mapped.
# Cases: (1) COMPLETENESS: every id of `evidence-record.sh --list pre` + `--list main` has an `@gate` row in the table or is selected by a dedicated block
# of the guard (named below); (2) one representative path per gate selects it, in a scratch repo holding the REAL guard, tables and recorder
# (EXTRA_TSV=<file> swaps the table: the mutation proof drops the card-coverage and skill-audit rows -> RED); (3) the replayed fault itself;
# (4) a control: a notes file selects no gate.
# provenance: candidate; ttl: 2027-03-14; pinning: true
# derived: reading -- the representative paths come from the gates' scripts (scripts/card-coverage.sh, scripts/skill-audit.py, ...), not from a trace.
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
extra="${EXTRA_TSV:-$root/benchmarks/prepush-extra-inputs.tsv}"
[[ -f "$extra" ]] || { echo "FAIL: no extra-inputs table at $extra" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-ckfast.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-72s %s\n' "$1" "$3"; else printf '  FAIL %-72s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

# (1) completeness, read from the REAL recorder: the ids of check-fast are its `pre` + `main` groups
ids="$(cd "$root" && { bash scripts/evidence-record.sh --list pre; bash scripts/evidence-record.sh --list main; } 2>/dev/null | tr ' ' '\n' | grep -v '^$')"
[[ -n "$ids" ]] || { echo "FAIL: no gate ids from evidence-record.sh --list" >&2; exit 2; }
# gates a dedicated block of prepush-guard.sh selects (not an `@gate` row): the job each one becomes
ELSEWHERE=" skill-weight gate-hygiene template-version "
missing=""
for g in $ids; do
  case "$ELSEWHERE" in *" $g "*) continue ;; esac
  grep -q "^@gate	$g	" "$extra" || missing="$missing $g"
done
check "every check-fast gate has an @gate row or a dedicated guard block (missing:${missing:- none})" "" "$missing"

F="$T/repo"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks docs
cp "${GUARD:-$root/scripts/prepush-guard.sh}" scripts/prepush-guard.sh
cp "$root/scripts/evidence-record.sh" "$root/scripts/rules-check.py" scripts/
cp "$root/docs/RULES.md" docs/RULES.md
cp "$extra" benchmarks/prepush-extra-inputs.tsv
cp "$root/benchmarks/suite-inputs.tsv" "$root/benchmarks/prepush-eval-weights.tsv" benchmarks/
cp "$root/scripts/tests/fixtures/prepush-blind-weights.tsv" benchmarks/selftest-weights.tsv || exit 2   # pinned (not the live re-measured table): the verdict must not move when a re-weigh does
mkdir -p benchmarks/eval/selftest.d benchmarks/eval/lib; cp "$root/benchmarks/eval/selftest.sh" benchmarks/eval/; cp "$root/benchmarks/eval/selftest.d/"*.sh benchmarks/eval/selftest.d/
{ grep -hv '^#' benchmarks/suite-inputs.tsv benchmarks/prepush-extra-inputs.tsv | grep -v '^@' | cut -f1; } | sort -u | while IFS= read -r s; do
  [[ -n "$s" ]] || continue; mkdir -p "$(dirname "$s")"; : > "$s"; done
# the dedicated blocks (skill-weight, gate-hygiene) skip a probe that is not a file: an empty one each lets them select
mkdir -p _shared/probes prod-new/template/scripts; : > _shared/probes/skill-weight.sh; : > prod-new/template/scripts/gate-hygiene-fitness.sh
mkdir -p notes; echo x > notes/n.md
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)

# MUTATION CASES (p729): the guard's three ways of selecting a check-fast gate are what this suite gates: the `@gate` rows, the dedicated skill-weight block, the rules-current block derived from docs/RULES.md.
# Each mutant is ONE planted change in its OWN copy of the guard, staged INSIDE its own fresh root (<tmp>/m-<name>.XXXXXX) and run over THE SAME fixture repo built above (built once): the anchor must
# hit EXACTLY once, the copy must PARSE (bash -n), and for one path the real guard and the mutant must print EXACTLY the expected job lines and rc 0 (the real list minus the dropped jobs).
# A crash is not RED, a neuter is not RED. TEST ONLY: SELFTEST_MUTATIONS_ONLY=1 runs just this block (after the fixture build).
mfails=0
# shellcheck disable=SC2016  # anchors are program text, not expansions
if [[ -z "${GUARD:-}" ]]; then
  mutant() { # name anchor replacement path drop-regex -> RED iff the mutated guard selects exactly the real jobs minus the dropped ones
    local md r m mo rc want red=0 gs="$root/scripts/prepush-guard.sh"
    md="$(mktemp -d "$T/m-$1.XXXXXX")" || return 1
    if ! OLD="$2" NEW="$3" SRC="$gs" OUT="$md/guard.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(1)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))'; then echo "  FAIL [mutation $1 not RED]: the anchor did not hit exactly once" >&2; mfails=$((mfails + 1)); return 0; fi
    if cmp -s "$gs" "$md/guard.sh"; then echo "  FAIL [mutation $1 not RED]: the mutant is identical to the gate (a neuter)" >&2; mfails=$((mfails + 1)); return 0; fi
    # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
    if ! bash -n "$md/guard.sh" 2>/dev/null; then echo "  FAIL [mutation $1 not RED]: the mutant does not parse (a crash)" >&2; mfails=$((mfails + 1)); return 0; fi
    mkdir -p "$(dirname "$4")"; echo "# change $RANDOM" >> "$4"; git add -A; git commit -q -m "mutant touch $4" || { echo "  FAIL [mutation $1 not RED]: cannot commit the probe change" >&2; mfails=$((mfails + 1)); return 0; }
    r="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err" | grep -F $'select\tjob\t' | cut -f3 | tr '\n' ' ')"
    mo="$(bash "$md/guard.sh" --base "$base" --head HEAD --plan 2>>"$T/err")"; rc=$?
    m="$(grep -F $'select\tjob\t' <<<"$mo" | cut -f3 | tr '\n' ' ')"
    git reset -q --hard "$base"
    want="$(tr ' ' '\n' <<<"$r" | grep -vE -- "$5" | grep -v '^$' | tr '\n' ' ')"
    if [[ "$rc" == 0 && "$r" != "$want" && -n "$want" && "$m" == "$want" ]]; then red=1; fi
    CASES=$((CASES + 1))   # a mutant is a case of the summary line (the crash and neuter runs live in subshells and add none)
    if (( red )); then echo "MUTATION-RED: $1"; else echo "  FAIL [mutation $1 not RED]: rc=$rc want 0; real='$r' mutant='$m' want '$want'" >&2; mfails=$((mfails + 1)); fi
  }
  # GUARD PROOF (p729): every mutant is also run as a CRASH (a syntax error planted on its own executable line) and as a NEUTER (replacement == original); neither may print MUTATION-RED, each must be refused
  # with this case's own FAIL line. Both runs are in command substitutions, so their refusals are consumed here and never counted as the suite's own failures.
  mcase() { # same arguments as mutant
    local o
    mutant "$@"
    o="$(mutant "$1" "$2" "$3"$'\n    @@@ ( syntax error' "${@:4}" 2>&1)"
    [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; mfails=$((mfails + 1)); }
    o="$(mutant "$1" "$2" "$2" "${@:4}" 2>&1)"
    [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; mfails=$((mfails + 1)); }
  }
  # 1. the `@gate` rows select nothing (the row's job is never raised) -> a card change selects no gate of check-fast (the 2026-12-14 fault)
  mcase gate-rows-select-nothing '    job "gate-$gid" "$gcmd"' '    continue' prod-architect/references/x.md '^gate-'
  # 2. the dedicated skill-weight block raises no job -> a reference file no longer selects skill-weight
  mcase skill-weight-not-raised "job skill-weight 'bash _shared/probes/skill-weight.sh'" ':' prod-architect/references/x.md '^skill-weight$'
  # 3. the rules-current block derived from docs/RULES.md raises no job -> a script a RULES.md row names no longer selects rules-current (dac97f86)
  mcase rules-current-not-raised "job gate-rules-current 'python3 -I -B scripts/rules-check.py'" ':' scripts/suite-inputs-check.sh '^gate-rules-current$'
  if [[ -n "${SELFTEST_MUTATIONS_ONLY:-}" ]]; then printf 'mutation cases: %s failed\n' "$mfails"; [[ "$mfails" == 0 ]]; exit; fi
fi
FAILED=$((FAILED + mfails))

# plan_jobs <path>...: commit a change to each path, the job names the plan selects (space-joined, framed by spaces)
plan_jobs() {
  local p; for p in "$@"; do mkdir -p "$(dirname "$p")"; echo "# change $RANDOM" >> "$p"; done
  git add -A && git commit -q -m "touch $*" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"
  echo " $(grep -F 'select	job	' <<<"$out" | cut -f3 | tr '\n' ' ')"
  git reset -q --hard "$base"
}
# sel <path> <job>: yes when the plan for a change to <path> selects <job>
sel() { case "$(plan_jobs "$1")" in *" $2 "*) echo yes ;; *) echo no ;; esac; }

# (2) one representative path per gate (what the gate's script reads)
while IFS='|' read -r gate path job; do
  [[ -n "$gate" ]] || continue
  check "gate $gate: a change to $path selects $job" yes "$(sel "$path" "$job")"
done <<'ROWS'
ci-workflows-valid|.github/workflows/pr.yaml|gate-ci-workflows-valid
shell-correctness|.shellcheckrc|gate-shell-correctness
skills-structural|prod-spec/references/x.md|gate-skills-structural
agents-token-budget|agents/prod-validator.md|gate-agents-token-budget
skill-weight|prod-architect/references/x.md|skill-weight
host-vocabulary|_shared/hosts.md|gate-host-vocabulary
policy-coverage|_shared/tier-policy.yaml|gate-policy-coverage
row-vacuity|_shared/probes/verify-standard.sh|gate-row-vacuity
row-catalogue|_shared/probes/verify-standard.d/rows.d/x.tsv|gate-row-catalogue
liability-registries|registries/waivers.yaml|gate-liability-registries
gate-hygiene|scripts/x.sh|gate-hygiene
gates-are-driven-template|prod-new/template/scripts/x.sh|gate-gates-are-driven-template
gates-are-driven|Makefile|gate-gates-are-driven
gates-are-driven-scripts|scripts/x.sh|gate-gates-are-driven-scripts
gates-are-driven-modules|prod-new/modules/db-sqlite/scripts/x.sh|gate-gates-are-driven-modules
db-image-pin|prod-new/modules/db-postgres/db/image.lock|gate-db-image-pin
db-test-ci-wired|.github/workflows/pr.yaml|gate-db-test-ci-wired
db-conf-check|prod-new/modules/db-postgres/db/x.conf|gate-db-conf-check
db-migration-lint|prod-new/modules/db-postgres/db/migrations/x.sql|gate-db-migration-lint
card-lint|prod-architect/cards/index.tsv|gate-card-lint
card-coverage|prod-architect/cards/index.tsv|gate-card-coverage
skill-audit|prod-architect/references/x.md|gate-skill-audit
undefined-helper|scripts/tests/x-selftest.sh|gate-undefined-helper
counts-current|README.md|gate-counts-current
rules-current|docs/RULES.md|gate-rules-current
time-budget|benchmarks/time-budget.tsv|gate-time-budget
gates-are-driven-ratified|verification/ratified/x.md|gate-gates-are-driven-ratified
template-version|prod-new/TEMPLATE-DIGEST|template-digest
gap-report-consistent|.prod/gap-report.md|gate-gap-report-consistent
template-workflow-pins|prod-new/template/.github/workflows/ci.yaml|gate-template-workflow-pins
tool-pins-fresh|benchmarks/tool-pins.tsv|gate-tool-pins-fresh
pipeline-graph|_shared/pipeline.yaml|gate-pipeline-graph
ROWS

# (3) the replayed fault: a reference file of the architect selects card-coverage AND skill-audit (and card-lint, which reads sources.tsv)
check "2026-12-14: prod-architect/references/x.md selects card-coverage" yes "$(sel prod-architect/references/x.md gate-card-coverage)"
check "2026-12-14: prod-architect/references/x.md selects skill-audit" yes "$(sel prod-architect/references/x.md gate-skill-audit)"
check "2026-12-14: prod-architect/references/sources.tsv selects card-lint" yes "$(sel prod-architect/references/sources.tsv gate-card-lint)"
check "2026-12-14: prod-architect/cards/x.md selects card-coverage" yes "$(sel prod-architect/cards/x.md gate-card-coverage)"
# dac97f86: a script docs/RULES.md names (R31's scripts/suite-inputs-check.sh) selects rules-current, derived from the document
check "dac97f86: scripts/suite-inputs-check.sh (named by a RULES.md row) selects rules-current" yes "$(sel scripts/suite-inputs-check.sh gate-rules-current)"
# (4) control
ctl="$(plan_jobs notes/n.md)"
check "control: a notes file selects no gate" "" "$(tr ' ' '\n' <<<"$ctl" | grep -E '^gate-|^template-digest$|^skill-weight$' | tr '\n' ' ')"

# (5) every @gate row's command, extracted by the guard's OWN `gcmd=` line (eval'd here), parses and carries no literal escape: a row that cannot run is caught
# (2026-12-14: gates-are-driven-modules reached `bash -c` as \"\$d\" and died on a syntax error, blocking every push that touched Makefile/.github)
gline="$(grep '^    gcmd=' "${GUARD:-$root/scripts/prepush-guard.sh}")"
[[ -n "$gline" ]] || { echo "FAIL: no gcmd= line in the guard" >&2; exit 2; }
bad=""; n=0
while IFS= read -r gid; do
  [[ -n "$gid" ]] || continue
  gcmd=""; eval "$gline"; n=$((n + 1))
  # EXECUTED (in the fixture, where the gate's inputs are absent so it fails fast): a shell parse failure is the only thing that must never appear
  gout="$(timeout 30 bash -c "$gcmd" 2>&1 </dev/null)"   # captured whole: grep -q in a pipe under pipefail would SIGPIPE the writer and read as "no match"
  if [[ -z "$gcmd" ]] || grep -qE 'syntax error|unexpected (token|EOF)|unterminated' <<<"$gout"; then bad="$bad $gid"; fi
done < <(grep '^@gate	' "$extra" | cut -f2 | sort -u)
check "all $n @gate commands, as the guard reads them, run without a shell syntax error (bad:${bad:- none})" "" "$bad"

[[ -s "$T/err" ]] && head -5 "$T/err" >&2
printf 'prepush-checkfast-selection selftest: %s case(s), %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
