#!/usr/bin/env bash
# ci-mutation-shard.sh -- run ONE LEG of the selftests' MUTATION modes and refuse anything short of "every mutant of my slice ran and went RED".
#
# Usage: ci-mutation-shard.sh "<suite> [<suite> ...]" <i> <n>      (a leg runs its suites in order, each on its slice i/n)
#        ci-mutation-shard.sh --plan                                (print the suites of benchmarks/mutation-shards.tsv)
#
# WHY: CI ran each selftest's DEFAULT mode only; two mutation modes broke silently on 2026-12-11 (a control red after a pool change,
# 0 mutants run; one mutant stale after a sweep). This script is what the `mutation-modes` job of pr.yaml calls, so the YAML stays thin.
#
# A leg FAILS on: a red control (the suite's own exit 2 / non-zero with no mutant lines), a mutant that is not RED (GREEN, ERROR, did
# not apply, did not parse), a NOT VERIFIED mutant (a guard that skipped; MUTATION_ALLOW_NOT_VERIFIED=1 tolerates it on a host that
# lacks the tool, never in CI), a mutant of the slice with no result line or two, a result line for a mutant outside the slice, a
# mutant count that differs from benchmarks/mutation-shards.tsv, a leg whose n differs from the plan's shard count, and a SIGINT
# that is ignored (a suite launched with `&` from a non-interactive shell inherits SIG_IGN, which falsely reddens its INT cases).
# ACCOUNTING across legs: the suite writes EVERY mutant it meets (run or skip) to MUTANT_SHARD_MANIFEST; this script recomputes the
# slice (ordinal % n == i) itself, so n legs that each pass cover the whole table, each mutant exactly once.
# CONTROL COST: gate-run-cached / selftest-pool / lint-parallel / gate-cache-wiring run their control (the guarding cases on the
# UNMUTATED subject) once per leg, a few seconds to ~20 s; a red control stops that leg before any mutant.
# derived-from: none -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
plan=${MUTATION_PLAN:-$here/benchmarks/mutation-shards.tsv}

suite_cmd() { # suite -> "<fmt> <command>"; MUTATION_SUITE_TABLE (a TSV of suite, fmt, command) replaces the table: the selftest's fake suites
  if [ -n "${MUTATION_SUITE_TABLE:-}" ]; then awk -F'\t' -v s="$1" '$1 == s { print $2 " " $3; f = 1 } END { exit !f }' "$MUTATION_SUITE_TABLE"; return; fi
  # (fmt: A = RED|GREEN|ERROR|NOT VERIFIED <id> lines, H = `ok   mutant <id> RED` / `FAIL mutant <id> ...`)
  case $1 in
    gate-cache-wiring) echo "A bash scripts/tests/gate-cache-wiring-selftest.sh --mutations" ;;
    evidence-cache-ci) echo "A bash scripts/tests/evidence-cache-ci-selftest.sh --mutations" ;;
    grade-findings-sh) echo "A bash benchmarks/eval/corpus/prod-review/_lib/grade_findings-selftest.sh --mutations" ;;
    grade-findings-py) echo "A python3 benchmarks/eval/corpus/prod-review/_lib/grade_findings_selftest.py --mutations" ;;
    selftest-pool) echo "A bash scripts/tests/selftest-pool-selftest.sh --mutations" ;;
    gate-run-cached) echo "A bash scripts/tests/gate-run-cached-selftest.sh --mutations" ;;
    lint-parallel) echo "A bash scripts/tests/lint-parallel-selftest.sh --mutations" ;;
    host-live-smoke) echo "H bash scripts/tests/host-live-smoke-selftest.sh --mutants" ;;
    *) return 1 ;;
  esac
}
die() { echo "FAIL ci-mutation-shard: $*" >&2; exit 1; }

# CONTENT GATE: a suite's mutation mode runs only when one of its inputs (column 4 of the plan) changed against the base. Base: MUT_BASE (a push
# event's `before`), else the merge base with origin/master, else HEAD~1 when that merge base is HEAD itself (master). No usable base, no inputs
# column, or MUT_GATE=0: RUN (fail open to running, never to skipping). An unchanged suite reports "skipped: inputs unchanged (<tree key>)" and passes.
compute_gate_base() {
gate_base=""
if [ "${MUT_GATE:-1}" != 0 ]; then
  gate_base=${MUT_BASE:-}
  if [ -z "$gate_base" ]; then
    gate_base=$(git merge-base origin/master HEAD 2>/dev/null) || gate_base=""
    if [ -n "$gate_base" ] && [ "$gate_base" = "$(git rev-parse HEAD 2>/dev/null)" ]; then gate_base=$(git rev-parse -q --verify HEAD~1 2>/dev/null) || gate_base=""; fi
  fi
  case $gate_base in *[!0-9a-f]*) gate_base="" ;; esac
  case $gate_base in *[!0]*) ;; *) gate_base="" ;; esac # all zeros (a new branch's `before`)
  if [ -n "$gate_base" ] && ! git cat-file -e "$gate_base^{commit}" 2>/dev/null; then gate_base=""; fi
fi
}
would_skip() { # suite -> 0 when its inputs (plan column 4) are unchanged against gate_base
  local row inputs
  row=$(grep -v '^#' "$plan" | awk -F'\t' -v s="$1" '$1 == s { print; exit }'); inputs=$(printf '%s' "$row" | cut -f4)
  [ -n "$gate_base" ] && [ -n "$inputs" ] || return 1
  # shellcheck disable=SC2086 # the pathspecs are the plan's, space separated
  git diff --quiet "$gate_base" HEAD -- $inputs 2>/dev/null
}
if [ "${1:-}" = "--gate-check" ]; then # --gate-check "<suites>": prints run=yes|no (yes when any suite would run), so the workflow installs its tools only when needed
  [ $# -eq 2 ] || { echo 'usage: ci-mutation-shard.sh --gate-check "<suite>..."' >&2; exit 2; }
  cd "$here" || exit 2; compute_gate_base; r=no
  for x in $2; do would_skip "$x" || r=yes; done
  echo "run=$r"; exit 0
fi
if [ "${1:-}" = "--matrix" ]; then # --matrix: prints `matrix=<json>` and `any=yes|no` (GITHUB_OUTPUT lines): the legs the `mutation-plan` job hands to `mutation-modes`
  [ $# -eq 1 ] || { echo 'usage: ci-mutation-shard.sh --matrix' >&2; exit 2; }
  # ONLY the legs of a suite whose inputs changed (would_skip is the leg's own gate, so a leg listed here is a leg that would run); a plan row with
  # N shards lists N legs, each leg is the SAME slice it always was (suite, i, n), so no leg's work grows. When no suite would run, ONE leg (the plan's
  # first) is listed anyway: it skips on its own gate and passes, so the job never has an empty matrix (GitHub fails that) and never reports skipped
  # (`gates` counts a skipped job as a failure).
  cd "$here" || exit 2; compute_gate_base; any=no; items=""; first=""
  while IFS=$'\t' read -r s _ sh _; do
    case $sh in ''|*[!0-9]*) die "plan row $s: shards is not an integer" ;; esac
    i=0
    while [ "$i" -lt "$sh" ]; do
      leg=$(printf '{"name":"%s %s/%s","suites":"%s","i":%s,"n":%s}' "$s" "$i" "$sh" "$s" "$i" "$sh")
      [ -n "$first" ] || first=$leg
      if ! would_skip "$s"; then any=yes; items="${items:+$items,}$leg"; fi
      i=$((i + 1))
    done
  done < <(grep -v '^#' "$plan" | awk -F'\t' 'NF >= 3')
  [ -n "$first" ] || die "the plan has no rows"
  echo "matrix={\"include\":[${items:-$first}]}"; echo "any=$any"; exit 0
fi
if [ "${1:-}" = "--plan" ]; then grep -v '^#' "$plan" | awk -F'\t' 'NF >= 3 { print $1 }'; exit 0; fi
[ $# -eq 3 ] || { echo 'usage: ci-mutation-shard.sh "<suite>..." <i> <n> | --plan' >&2; exit 2; }
suites=$1; si=$2; sn=$3
case $si$sn in *[!0-9]*|'') die "i and n must be non-negative integers (got $si/$sn)" ;; esac
[ "$sn" -ge 1 ] && [ "$si" -lt "$sn" ] || die "need 0 <= i < n (got $si/$sn)"
. "$(dirname "${BASH_SOURCE[0]}")/mutant-shard.sh" # the suites' own spec check: the same rule for i/n on both sides
mutant_shard_valid "$si/$sn" || die "i/n is not a valid shard spec (got $si/$sn)"

# a SIGINT that is ignored on entry cannot be reset by this shell and is inherited by every suite: INT cases would go falsely red
python3 -c 'import signal, sys; sys.exit(1 if signal.getsignal(signal.SIGINT) == signal.SIG_IGN else 0)' ||
  die "SIGINT is ignored in this process (launched with '&' from a non-interactive shell?): run the leg in the foreground"

# SIGPIPE ignored on entry (a CI runner / python subprocess launches steps that way, be013620) is inherited by every suite and changes how a
# `cmd | head` writer dies: a guard against such a pipeline passes when it should be RED. A shell cannot un-ignore it, so re-exec once with the default.
if [ -z "${CI_MUTATION_SHARD_PIPE_DEFAULT:-}" ] && command -v perl >/dev/null 2>&1; then
  CI_MUTATION_SHARD_PIPE_DEFAULT=1 exec perl -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV or die "exec: $!"' bash "$0" "$@"
fi

cd "$here" || exit 2
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ci-mut.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
rc_all=0
compute_gate_base
for suite in $suites; do
  row=$(grep -v '^#' "$plan" | awk -F'\t' -v s="$suite" '$1 == s { print; exit }')
  [ -n "$row" ] || { echo "FAIL $suite: no row in $plan"; rc_all=1; continue; }
  want_total=$(printf '%s' "$row" | cut -f2); want_shards=$(printf '%s' "$row" | cut -f3)
  [ "$sn" -eq "$want_shards" ] || { echo "FAIL $suite: this leg is $si/$sn but the plan says $want_shards shard(s)"; rc_all=1; continue; }
  spec=$(suite_cmd "$suite") || { echo "FAIL $suite: no command known"; rc_all=1; continue; }
  fmt=${spec%% *}; cmd=${spec#* }
  if would_skip "$suite"; then
    inputs=$(printf '%s' "$row" | cut -f4)
    # shellcheck disable=SC2086 # the pathspecs are the plan's, space separated
    key=$(git ls-tree -r HEAD -- $inputs 2>/dev/null | shasum | cut -c1-12)
    echo "ok   $suite $si/$sn: skipped: inputs unchanged ($key) since ${gate_base:0:12}"; continue
  fi
  log=$scratch/$suite.log; man=$scratch/$suite.manifest; : > "$man"
  t0=$(date +%s)
  if [ "$sn" -gt 1 ]; then export MUTANT_SHARD="$si/$sn"; else unset MUTANT_SHARD; fi
  # foreground, never `&`, and no pipe into `tee` that would make the suite's stdout a pipe it cannot outlive: log to a file, then show it
  MUTANT_SHARD_MANIFEST="$man" $cmd > "$log" 2>&1; rc=$?
  unset MUTANT_SHARD
  secs=$(( $(date +%s) - t0 ))
  tail -n 25 "$log"
  # results: "<STATUS> <id>" per mutant the suite reported
  if [ "$fmt" = H ]; then
    awk '$1 == "ok" && $2 == "mutant" && $4 == "RED" { print "RED", $3 } $1 == "FAIL" && $2 == "mutant" { id = $3; sub(/:$/, "", id); print "BAD", id }' "$log"
  else
    awk '$1 == "RED" || $1 == "GREEN" || $1 == "ERROR" { print $1, $2 } $1 == "NOT" && $2 == "VERIFIED" { print "NOTVERIFIED", $3 }' "$log"
  fi | sed 's/ *$//' > "$scratch/$suite.res"
  nres=$(wc -l < "$scratch/$suite.res" | tr -d ' ')
  bad=""
  if [ "$sn" -gt 1 ]; then
    # manifest: every mutant, once, and as many as the plan says; the slice is recomputed here, not trusted from the suite
    nman=$(wc -l < "$man" | tr -d ' ')
    [ "$nman" -eq "$want_total" ] || bad="$bad manifest-has-$nman-mutants-plan-says-$want_total"
    [ "$(cut -f2 "$man" | sort | uniq -d | wc -l | tr -d ' ')" -eq 0 ] || bad="$bad duplicate-mutant-id-in-the-suite"
    awk -F'\t' -v i="$si" -v n="$sn" '$1 % n == i { print $2 }' "$man" | sort > "$scratch/$suite.expect" || bad="$bad expected-slice-listing-aborted"
    awk -F'\t' -v i="$si" -v n="$sn" '($1 % n == i) != ($3 == "run") { print "slice-disagrees-on-" $2 }' "$man" | tr '\n' ' ' > "$scratch/$suite.slice" || bad="$bad slice-check-aborted"
    [ ! -s "$scratch/$suite.slice" ] || bad="$bad $(cat "$scratch/$suite.slice")"
  else
    [ "$nres" -eq "$want_total" ] || bad="$bad results-$nres-plan-says-$want_total"
    # an unsharded suite's mutants are named in prose (grade_findings): counted, not matched by id
  fi
  # the reported ids must be EXACTLY the slice (sharded legs): no mutant of the slice missing, none of another leg's present
  if [ "$sn" -gt 1 ]; then
    [ "$(awk '{ print $2 }' "$scratch/$suite.res" | sort | uniq -d | wc -l | tr -d ' ')" -eq 0 ] || bad="$bad a-mutant-reported-twice"
    awk '{ print $2 }' "$scratch/$suite.res" | sort > "$scratch/$suite.got" || bad="$bad reported-ids-listing-aborted"
    miss=$(comm -23 "$scratch/$suite.expect" "$scratch/$suite.got" | tr '\n' ',')
    extra=$(comm -13 "$scratch/$suite.expect" "$scratch/$suite.got" | tr '\n' ',')
    [ -z "$miss" ] || bad="$bad not-run:$miss"
    [ -z "$extra" ] || bad="$bad outside-the-slice:$extra"
  fi
  # KNOWN-GREEN (plan column 5, Linux only): a mutant that is GREEN on a Linux runner for a measured reason, named with its reason. It may be GREEN
  # there and nowhere else is tolerated; the day it turns RED the leg FAILS (a stale exemption), so the list cannot rot.
  known=$(printf '%s' "$row" | cut -f5); tol=0
  if [ -n "$known" ] && [ "${MUT_UNAME:-$(uname -s)}" = Linux ]; then
    for k in $known; do
      kid=${k%%:*}
      if grep -q "^GREEN $kid\$" "$scratch/$suite.res"; then grep -v "^GREEN $kid\$" "$scratch/$suite.res" > "$scratch/$suite.res2"; mv "$scratch/$suite.res2" "$scratch/$suite.res"; tol=1; echo "note $suite: mutant $kid is GREEN on Linux (known, plan column 5): not counted RED"
      elif grep -q "^RED $kid\$" "$scratch/$suite.res"; then bad="$bad known-green-$kid-is-RED-now(drop-it-from-the-plan)"; fi
    done
  fi
  # the suite's own exit: 0, or 1 when the ONLY failure was a tolerated known-GREEN mutant (any other non-RED is caught by the count below)
  if [ "$rc" -ne 0 ] && ! { [ "$rc" -eq 1 ] && [ "$tol" -ge 1 ]; }; then bad="$bad suite-exit-$rc(control red, a mutant not RED, or the suite broke)"; fi
  nred=$(grep -c '^RED ' "$scratch/$suite.res")
  nnv=$(grep -c '^NOTVERIFIED ' "$scratch/$suite.res")
  nother=$(grep -vc '^RED \|^NOTVERIFIED ' "$scratch/$suite.res")
  [ "$nother" -eq 0 ] || bad="$bad $nother-mutant(s)-not-RED:$(grep -v '^RED \|^NOTVERIFIED ' "$scratch/$suite.res" | tr ' \n' ': ')"
  if [ "$nnv" -gt 0 ] && [ "${MUTATION_ALLOW_NOT_VERIFIED:-}" != 1 ]; then bad="$bad $nnv-NOT-VERIFIED(a-guard-skipped)"; fi
  if [ -n "$bad" ]; then echo "FAIL $suite $si/$sn (${secs}s):$bad"; rc_all=1
  else echo "ok   $suite $si/$sn: $nred mutant(s) RED, $nnv not verified, ${secs}s"; fi
done
exit "$rc_all"
