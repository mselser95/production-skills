#!/usr/bin/env bash
# mutation-proof-check.sh -- every registered selftest must carry at least one MUTATION CASE: a planted change to the gate under test
# that the suite asserts turns RED. Static (reads the suite sources, runs nothing).
# CONVENTION (the one most suites already use): a non-comment line that names a mutation -- a helper call or definition such as
# `mut ...`, `mut()`, `mutant ...`, `mutate_line()`, `run_mutations()`, a `MUTATIONS=` / `MUT=` variable, or the words mutation/mutant/mutate
# at a word start. Comment-only lines do not count (a header that says "mutation" proves nothing). That a case really goes RED is the
# suite's own assertion; this check only refuses a suite with no such case at all. A suite with none needs a row in
# benchmarks/mutation-proof-exempt.tsv: `suite-path<TAB>kind<TAB>reason` (kind exempt|debt, reason mandatory). Stale rows FAIL.
# RUNTIME MODE (--evidence DIR): the static pass proves a case EXISTS, not that it went RED (`echo mutation` satisfies it). With --evidence the static
# pass runs first, then every suite it counted as covered (YES) must have a record DIR/mutred/<sha256 of suite path>.rec written by scripts/run-suite.sh
# (`suite`,`rc`,`red` lines) with rc 0 and red >= 1, red = the number of `MUTATION-RED: <name>` lines the suite printed in that run. A missing record,
# a failed run or zero lines FAILS (fail-closed). Locally DIR is the stamp dir (SUITE_STAMP_DIR, else <git common dir>/suite-stamps).
# NOT-REAL OVERRIDE (benchmarks/mutation-proof-notreal.tsv, `suite<TAB>reason`, reason mandatory): the word list above is a heuristic, and a suite
# can mention "mutation" without mutating the gate under test (a spec field, a canned-string classifier, a fixture patch the probe applies). A suite
# listed there is treated as having NO mutation case, whatever its source says, so it needs a real exemption or a `debt` row in the exempt file
# (else NOTREAL-NO-DEBT). A row with no reason fails (BAD-NOTREAL-ROW); a row for a suite that is not registered fails (STALE-NOTREAL).
# Usage: mutation-proof-check.sh [--root DIR] [--suites FILE] [--exempt FILE] [--notreal FILE] [--evidence DIR [--only FILE]]
# Exit: 0 every suite proven or exempt . 1 a gap . 2 refused to answer.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suites_f="" exempt="" notreal="" base="$root" evid="" only=""
while (( $# )); do
  case "$1" in
    --root) base="${2:-}"; shift 2 ;; --suites) suites_f="${2:-}"; shift 2 ;; --exempt) exempt="${2:-}"; shift 2 ;; --notreal) notreal="${2:-}"; shift 2 ;; --evidence) evid="${2:-}"; [[ -n "$evid" ]] || { echo "mutation-proof-check: --evidence needs a dir" >&2; exit 2; }; shift 2 ;;
    --only) only="${2:-}"; [[ -f "$only" ]] || { echo "mutation-proof-check: --only needs a file of suite paths" >&2; exit 2; }; shift 2 ;;
    *) echo "mutation-proof-check: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ -n "$exempt" ]] || exempt="$base/benchmarks/mutation-proof-exempt.tsv"
[[ -f "$exempt" ]] || { echo "mutation-proof-check: $exempt missing" >&2; exit 2; }
[[ -n "$notreal" ]] || notreal="$base/benchmarks/mutation-proof-notreal.tsv"
[[ -f "$notreal" ]] || notreal=/dev/null
list=$(if [[ -n "$suites_f" ]]; then cat "$suites_f"; else bash "$root/scripts/evidence-record.sh" --list suites; fi) || exit 2
[[ -n "$list" ]] || { echo "mutation-proof-check: no registered suites (a check of nothing)" >&2; exit 2; }
re='(^|[^[:alpha:]])(mutat|mutant)|(^|[^[:alpha:]_])[[:alpha:]_]{0,12}mut([^[:alpha:]]|$)|MUT[A-Z_]*='
proven=$(while IFS= read -r s; do
  [[ -n "$s" ]] || continue
  [[ -f "$base/$s" ]] || { echo "MISSING	$s"; continue; }
  # grep -c, not -q: -q exits early and SIGPIPEs the first grep, which pipefail turns into a coin-flip
  n=$(grep -vE '^[[:space:]]*#' "$base/$s" | grep -ciE "$re")
  if [[ ${n:-0} -gt 0 ]]; then echo "YES	$s"; else echo "NO	$s"; fi
done <<<"$list")
awk -F'\t' '
  FILENAME == ARGV[1] { if ($0 ~ /^#/ || $0 == "") next; if (NF < 2 || $2 ~ /^[ ]*$/) { print "FAIL BAD-NOTREAL-ROW (need suite path and a reason): " $0; bad++ } else { notreal[$1] = 1 }; next }
  FILENAME == ARGV[2] { if ($0 ~ /^#/ || $0 == "") next; if (NF < 3 || $3 ~ /^[ ]*$/ || ($2 != "exempt" && $2 != "debt")) { print "FAIL BAD-EXEMPT-ROW (need path, exempt|debt, a reason): " $0; bad++ }
              else { kind[$1] = $2 }; next }
  { seen[$2] = 1
    if ($1 == "MISSING") { print "FAIL MISSING-SUITE " $2 " is registered but not on disk"; bad++; next }
    if ($1 == "YES" && ($2 in notreal)) { $1 = "NO" }
    if ($1 == "YES") { proven++; if ($2 in kind) { print "FAIL STALE-EXEMPT " $2 " now has a mutation case: delete its exemption row"; bad++ } next }
    if ($2 in kind) { if (kind[$2] == "exempt") exm++; else debt++; next }
    if ($2 in notreal) { print "FAIL NOTREAL-NO-DEBT " $2 " is listed as not-real but has no debt or exemption row"; bad++; next }
    print "FAIL NO-MUTATION-CASE " $2 " has no mutation case and no exemption row (reason required)"; bad++ }
  END { for (k in notreal) if (!(k in seen)) { print "FAIL STALE-NOTREAL " k " is not a registered suite: delete its not-real row"; bad++ }
        for (k in kind) if (!(k in seen)) { print "FAIL STALE-EXEMPT " k " is not a registered suite: delete its exemption row"; bad++ }
        printf "mutation-proof-check: %d proven, %d exempt, %d debt, %d failing\n", proven, exm, debt, bad
        exit bad > 0 }
' "$notreal" "$exempt" - <<<"$proven"
static_rc=$?
[[ -n "$evid" ]] || exit "$static_rc"
# runtime pass over the covered suites (static failures stay failures; evidence is judged on top)
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }
ebad=0 ecov=0
while IFS=$'\t' read -r tag s; do
  [[ "$tag" == YES ]] || continue
  [[ -z "$only" ]] || grep -qxF -- "$s" "$only" || continue   # --only FILE: the runtime pass judges just these suites (one CI shard's slice); the static pass above stays whole
  ecov=$((ecov+1))
  rec="$evid/mutred/$(printf '%s' "$s" | sha).rec"
  if [[ ! -f "$rec" ]]; then echo "FAIL NO-EVIDENCE-RECORD $s has no run record ($rec): run it through scripts/run-suite.sh"; ebad=$((ebad+1)); continue; fi
  rrc=$(awk -F'\t' '$1=="rc" {print $2; exit}' "$rec"); red=$(awk -F'\t' '$1=="red" {print $2; exit}' "$rec")
  if [[ "$rrc" != 0 ]]; then echo "FAIL EVIDENCE-RUN-FAILED $s record says rc=${rrc:-?}"; ebad=$((ebad+1)); continue; fi
  if ! [[ "${red:-}" =~ ^[0-9]+$ ]] || (( red < 1 )); then echo "FAIL NO-MUTATION-RED $s ran but printed no 'MUTATION-RED: <name>' line (a mutation case that is not proven RED)"; ebad=$((ebad+1)); fi
done <<<"$proven"
echo "mutation-proof-check: evidence: $ecov covered, $ebad without RED evidence"
(( static_rc == 0 && ebad == 0 ))
