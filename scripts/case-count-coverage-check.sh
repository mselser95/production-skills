#!/usr/bin/env bash
# case-count-coverage-check.sh -- "every suite has a recorded case count" as a check, not a rule. NOT a mutation proof: that is mutation-proof-check.sh.
# Every registered selftest suite (`scripts/evidence-record.sh --list suites`) must have a row in benchmarks/mutation-baseline.md with a
# case count above 0, or a row in benchmarks/case-count-exempt.tsv: `suite-path<TAB>kind<TAB>reason`. kind is `exempt` (the suite genuinely
# cannot be mutated) or `debt` (it should have a row and has none yet). A reason is mandatory. The exemption file may not rot: a row whose
# suite is gone, or whose suite now has a counted row, FAILS (delete it). Reads files only, runs no suite.
# Usage: case-count-coverage-check.sh [--suites FILE] [--baseline FILE] [--exempt FILE]   (defaults: the repo's own)
# Exit: 0 every suite covered or exempt . 1 a gap . 2 refused to answer.
# provenance: candidate  ttl: 2027-06-30  pinning: false
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suites_f="" baseline="$root/benchmarks/mutation-baseline.md" exempt="$root/benchmarks/case-count-exempt.tsv"
while (( $# )); do
  case "$1" in
    --suites) suites_f="${2:-}"; shift 2 ;; --baseline) baseline="${2:-}"; shift 2 ;; --exempt) exempt="${2:-}"; shift 2 ;;
    *) echo "case-count-coverage-check: unknown argument $1" >&2; exit 2 ;;
  esac
done
for f in "$baseline" "$exempt"; do [[ -f "$f" ]] || { echo "case-count-coverage-check: $f missing" >&2; exit 2; }; done
list=$(if [[ -n "$suites_f" ]]; then cat "$suites_f"; else bash "$root/scripts/evidence-record.sh" --list suites; fi) || exit 2
[[ -n "$list" ]] || { echo "case-count-coverage-check: no registered suites (a check of nothing)" >&2; exit 2; }
exec awk -F'\t' -v BASE="$baseline" '
  BEGIN {
    while ((getline line < BASE) > 0)
      if (match(line, /^\| `[^`]+` \| [0-9]+ \|/)) { split(line, p, "`"); n = line; sub(/^[^|]*\|[^|]*\| */, "", n); sub(/ *\|.*/, "", n); cnt[p[2]] = n + 0 }
  }
  FILENAME == ARGV[1] { if ($0 ~ /^#/ || $0 == "") next; if (NF < 3 || $3 ~ /^[ ]*$/ || ($2 != "exempt" && $2 != "debt")) { print "FAIL BAD-EXEMPT-ROW (need path, exempt|debt, a reason): " $0; bad++ }
              else { kind[$1] = $2; reason[$1] = $3 }; next }
  { s = $0; if (s == "") next; b = s; sub(/.*\//, "", b); seen[s] = 1
    if (b in cnt && cnt[b] > 0) { covered++; if (s in kind) { print "FAIL STALE-EXEMPT " s " has a counted row (" cnt[b] "): delete its exemption row"; bad++ } next }
    if (s in kind) { if (kind[s] == "exempt") exm++; else debt++; if (kind[s] == "debt") debtlist = debtlist " " b; next }
    if (b in cnt) { print "FAIL ZERO-CASES " s " has a case-count baseline row of 0 and no exemption row (reason required)"; bad++ }
    else { print "FAIL NO-ROW " s " has no case-count baseline row and no exemption row"; bad++ } }
  END { for (k in kind) if (!(k in seen)) { print "FAIL STALE-EXEMPT " k " is not a registered suite: delete its exemption row"; bad++ }
        printf "case-count-coverage-check: %d covered, %d exempt, %d debt, %d failing\n", covered, exm, debt, bad
        exit bad > 0 }
' "$exempt" - <<<"$list"
