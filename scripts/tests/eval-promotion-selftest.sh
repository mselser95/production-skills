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
mk legacy heldout '"legacy"';         case_ "legacy on a non-frozen task -> RED" 1 "$subject" "$tmp/legacy"
mk dev dev -;                         case_ "dev task needs no record -> GREEN" 0 "$subject" "$tmp/dev"
mk n2 heldout '{"host":"claude","n":2,"date":"2026-12-11","bare_pass":0}'; case_ "n < 3 -> RED" 1 "$subject" "$tmp/n2"
mk over heldout "${P}4}";             case_ "bare_pass > n -> RED" 1 "$subject" "$tmp/over"
mk baddate heldout '{"host":"claude","n":3,"date":"yesterday","bare_pass":0}'; case_ "bad date -> RED" 1 "$subject" "$tmp/baddate"
mk bool heldout '{"host":"claude","n":3,"date":"2026-12-11","bare_pass":false}'; case_ "bare_pass false (bool) -> RED" 1 "$subject" "$tmp/bool"
# mutation: drop the bare-rate refusal; the bare 3/3 case must go GREEN (so the real check is what made it RED)
mut="$tmp/mut/promotion-check.sh"; mkdir -p "$tmp/mut"; sed 's/^\( *\)elif 3 \* b >= 2 \* n:.*MUT:bare-rate.*$/\1elif False:/' "$subject" >"$mut"
if [[ "$(grep -c 'elif False:' "$mut")" -eq 1 ]]; then ok=$((ok + 1)); echo "ok   mutation applied"; else failed=$((failed + 1)); echo "FAIL mutation not applied"; fi
ok0=$ok
case_ "mutant (bare-rate off) lets bare 3/3 through" 0 "$mut" "$tmp/bare3"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: bare-rate-off"; fi
# frozen-legacy list + pending-probe allowlist: fixtures live in a copy of the subject with its own list files
sd="$tmp/sd"; mkdir -p "$sd"; cp "$subject" "$sd/promotion-check.sh"
printf 'prod-x/t1\n' >"$sd/promotion-legacy.txt"; : >"$sd/promotion-pending.txt"
mk frozen heldout '"legacy"';  case_ "frozen legacy task -> GREEN" 0 "$sd/promotion-check.sh" "$tmp/frozen"
mkdir -p "$tmp/new/prod-x/t2"; printf '{"id":"t2","split":"heldout","promotion":"legacy"}\n' >"$tmp/new/prod-x/t2/task.json"
out="$(bash "$sd/promotion-check.sh" "$tmp/new" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"DEV bare-arm probe record"* ]]; then ok=$((ok + 1)); echo "ok   new task claiming legacy -> RED naming the probe record"; else failed=$((failed + 1)); echo "FAIL new legacy (rc $rc): $out"; fi
printf 'prod-x/t2 2026-12-14\n' >"$sd/promotion-pending.txt"
PROMOTION_TODAY=2026-12-13 case_ "pending-probe before expiry -> GREEN" 0 "$sd/promotion-check.sh" "$tmp/new"
PROMOTION_TODAY=2026-12-14 case_ "pending-probe on the expiry date -> RED" 1 "$sd/promotion-check.sh" "$tmp/new"
PROMOTION_TODAY=2027-01-01 case_ "pending-probe after expiry -> RED" 1 "$sd/promotion-check.sh" "$tmp/new"
mm() { mkdir -p "$tmp/m$1"; cp "$sd/promotion-"*.txt "$tmp/m$1/"; sed "$2" "$subject" >"$tmp/m$1/promotion-check.sh"; }
mm 1 's/^\( *\)if name in frozen:.*$/\1if True:/'
ok0=$ok
PROMOTION_TODAY=2026-12-13 case_ "mutant (accept any legacy) lets a new legacy task through" 0 "$tmp/m1/promotion-check.sh" "$tmp/new"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: accept-any-legacy"; fi
mm 2 's/ and today < pending\[name\]:.*$/:/'
ok0=$ok
PROMOTION_TODAY=2027-01-01 case_ "mutant (ignore expiry) lets an expired entry through" 0 "$tmp/m2/promotion-check.sh" "$tmp/new"
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: ignore-expiry"; fi
echo "$ok ok, $failed failed"
(( ok + failed )) || exit 2
(( failed == 0 ))
