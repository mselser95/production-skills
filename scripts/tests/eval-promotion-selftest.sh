#!/usr/bin/env bash
# eval-promotion-selftest.sh -- proves benchmarks/eval/promotion-check.sh: a heldout task needs a DEV bare-arm probe record
# (or "legacy"), and a bare pass rate >= 2/3 is refused. Hermetic. One line per case, then "N ok, M failed". Exit 0 | 1 | 2.
# Mutation: a copy of the subject with the bare-rate test (marked MUT:bare-rate) turned off must let the bare 3/3 case through.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the 2/3 threshold is the hypothesis of notes/papers/2026-12-11-eval-validity.md
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/promotion-check.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/promo-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
mk() { # <name> <split> <promotion-json or ->: a one-task corpus under $tmp/<name>
  local d="$tmp/$1/prod-x/t1"; mkdir -p "$d"
  if [[ "$3" == "-" ]]; then printf '{"id":"t1","split":"%s"}\n' "$2" >"$d/task.json"
  else printf '{"id":"t1","split":"%s","promotion":%s}\n' "$2" "$3" >"$d/task.json"; fi
}
case_() { # <label> <want-rc> <script> <root>
  local out rc; out="$(bash "$3" "$4" 2>&1)"; rc=$?
  if [[ $rc -eq $2 ]]; then ok=$((ok + 1)); echo "ok   $1"; else failed=$((failed + 1)); echo "FAIL $1 (rc $rc, want $2): $out"; fi
}
P='{"host":"claude","n":3,"date":"2026-12-11","bare_pass":'
mk missing heldout -;                 case_ "missing record -> RED" 1 "$subject" "$tmp/missing"
mk bare3 heldout "${P}3}";            case_ "bare 3/3 -> RED" 1 "$subject" "$tmp/bare3"
mk bare2 heldout "${P}2}";            case_ "bare 2/3 (the boundary) -> RED" 1 "$subject" "$tmp/bare2"
mk bare1 heldout "${P}1}";            case_ "bare 1/3 -> GREEN" 0 "$subject" "$tmp/bare1"
mk bare0 heldout "${P}0}";            case_ "bare 0/3 -> GREEN" 0 "$subject" "$tmp/bare0"
mk legacy heldout '"legacy"';         case_ "legacy -> GREEN" 0 "$subject" "$tmp/legacy"
mk dev dev -;                         case_ "dev task needs no record -> GREEN" 0 "$subject" "$tmp/dev"
mk n2 heldout '{"host":"claude","n":2,"date":"2026-12-11","bare_pass":0}'; case_ "n < 3 -> RED" 1 "$subject" "$tmp/n2"
mk over heldout "${P}4}";             case_ "bare_pass > n -> RED" 1 "$subject" "$tmp/over"
mk baddate heldout '{"host":"claude","n":3,"date":"yesterday","bare_pass":0}'; case_ "bad date -> RED" 1 "$subject" "$tmp/baddate"
mk bool heldout '{"host":"claude","n":3,"date":"2026-12-11","bare_pass":false}'; case_ "bare_pass false (bool) -> RED" 1 "$subject" "$tmp/bool"
# mutation: drop the bare-rate refusal; the bare 3/3 case must go GREEN (so the real check is what made it RED)
mut="$tmp/mut/promotion-check.sh"; mkdir -p "$tmp/mut"; sed 's/^\( *\)elif 3 \* b >= 2 \* n:.*MUT:bare-rate.*$/\1elif False:/' "$subject" >"$mut"
if [[ "$(grep -c 'elif False:' "$mut")" -eq 1 ]]; then ok=$((ok + 1)); echo "ok   mutation applied"; else failed=$((failed + 1)); echo "FAIL mutation not applied"; fi
case_ "mutant (bare-rate off) lets bare 3/3 through" 0 "$mut" "$tmp/bare3"
echo "$ok ok, $failed failed"
(( ok + failed )) || exit 2
(( failed == 0 ))
