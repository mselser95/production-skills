#!/usr/bin/env bash
# mutation-evidence-readiness.sh -- is MUTATION_PROOF_EVIDENCE=required safe to turn on in CI? The flip rule of docs/adr/0009-mutation-evidence-required.md,
# made checkable. Input: one evidence stamp dir per master run (the dir scripts/mutred-record.sh writes: <dir>/mutred/<sha256 of suite path>.rec, plus
# <dir>/run.tsv holding `conclusion<TAB>success` for a green master run). Prints READY, or NOT-READY and one reason per line; exit 0 / 1 (2 = refused).
# READY needs ALL of: (1) at least --runs (default 3) dirs, every one a green run; (2) in EVERY dir each registered suite that is not in the exempt/debt
# file has a record with rc 0 and red >= 1; (3) no record has a `mutsecs` line above --max-grow (default 5) seconds, and none lacks one (unmeasured is not ok);
# (4) the notreal file exists and every non-comment row ends in a `reviewed:YYYY-MM-DD` field.
# Usage: mutation-evidence-readiness.sh [--suites FILE] [--exempt FILE] [--notreal FILE] [--runs N] [--max-grow SECS] DIR...
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suites_f="" exempt="$root/benchmarks/mutation-proof-exempt.tsv" notreal="$root/benchmarks/mutation-proof-notreal.tsv" runs=3 grow=5 dirs=()
while (( $# )); do
  case "$1" in
    --suites) suites_f=${2:-}; shift 2 ;; --exempt) exempt=${2:-}; shift 2 ;; --notreal) notreal=${2:-}; shift 2 ;;
    --runs) runs=${2:-}; shift 2 ;; --max-grow) grow=${2:-}; shift 2 ;;
    -*) echo "mutation-evidence-readiness: unknown argument $1" >&2; exit 2 ;;
    *) dirs+=("$1"); shift ;;
  esac
done
[[ "$runs" =~ ^[0-9]+$ && "$grow" =~ ^[0-9]+$ ]] || { echo "mutation-evidence-readiness: --runs and --max-grow take whole numbers" >&2; exit 2; }
[[ -f "$exempt" ]] || { echo "mutation-evidence-readiness: $exempt missing" >&2; exit 2; }
if [[ -n "$suites_f" ]]; then list=$(cat "$suites_f") || exit 2; else list=$(bash "$root/scripts/evidence-record.sh" --list suites) || exit 2; fi
[[ -n "$list" ]] || { echo "mutation-evidence-readiness: no registered suites (a check of nothing)" >&2; exit 2; }
key() { printf '%s' "$1" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1; }
reasons=()
(( ${#dirs[@]} >= runs )) || reasons+=("only ${#dirs[@]} evidence dir(s), need $runs consecutive green master runs")
for d in "${dirs[@]}"; do
  awk -F'\t' '$1=="conclusion" && $2=="success" {f=1} END {exit !f}' "$d/run.tsv" 2>/dev/null || reasons+=("$d: not a green master run (no 'conclusion<TAB>success' in run.tsv)")
  while IFS= read -r s; do
    [[ -n "$s" ]] || continue
    awk -F'\t' -v s="$s" '!/^#/ && $1==s {f=1} END {exit !f}' "$exempt" && continue
    rec="$d/mutred/$(key "$s").rec"
    if [[ ! -f "$rec" ]]; then reasons+=("$d: $s has no record"); continue; fi
    rc=$(awk -F'\t' '$1=="rc" {print $2}' "$rec"); red=$(awk -F'\t' '$1=="red" {print $2}' "$rec"); ms=$(awk -F'\t' '$1=="mutsecs" {print $2}' "$rec")
    [[ "$rc" == 0 ]] || reasons+=("$d: $s run failed (rc=${rc:-?})")
    [[ "$red" =~ ^[0-9]+$ && "$red" -ge 1 ]] || reasons+=("$d: $s printed no MUTATION-RED line in its default run")
    if [[ ! "$ms" =~ ^[0-9]+$ ]]; then reasons+=("$d: $s mutation time unmeasured (no mutsecs)")
    elif (( ms > grow )); then reasons+=("$d: $s default run grew ${ms}s from its mutation (limit ${grow}s)"); fi
  done <<<"$list"
done
if [[ ! -f "$notreal" ]]; then reasons+=("notreal list $notreal missing: not reviewed")
else
  bad=$(awk -F'\t' '!/^#/ && NF>0 && $NF !~ /^reviewed:[0-9]{4}-[0-9]{2}-[0-9]{2}$/ {print $1}' "$notreal" | head -5 | tr '\n' ' ')
  [[ -z "$bad" ]] || reasons+=("notreal rows not reviewed: $bad")
fi
if (( ${#reasons[@]} == 0 )); then echo READY; exit 0; fi
echo NOT-READY; printf '  %s\n' "${reasons[@]}"; exit 1
