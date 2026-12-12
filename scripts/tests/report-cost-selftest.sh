#!/usr/bin/env bash
# report-cost-selftest.sh -- fixture jsonl built at runtime; report_cost.py must
# print n/a for missing fields (never 0), split hosts, price only with --rates,
# and refuse empty input with a non-zero exit.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R="$here/../../benchmarks/eval/report_cost.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
check() { n=$((n+1)); if [[ "$2" == 0 ]]; then :; else echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }
run() { python3 -I -B "$R" "$@"; }

cat > "$T/a.jsonl" <<'J'
{"arm":"skill","task":"t1","host":"codex","pass":true,"duration_s":10,"tokens_in":1000,"tokens_out":100}
{"arm":"skill","task":"t1","host":"codex","pass":false,"duration_s":30,"tokens_in":3000,"tokens_out":300}
{"arm":"bare","task":"t1","host":"claude","pass":true,"duration_s":20}
J
cat > "$T/rates.json" <<'J'
{"in": 2.0, "out": 10.0}
J
: > "$T/empty.jsonl"
printf '\n\n' > "$T/blank.jsonl"

out="$(run "$T/a.jsonl")"; rc=$?
check "ok exit" "$rc"
grep -q '^skill/t1/codex | 2 | 1/2 (50%) | 20.0 | 30.0 | 4000 | 400 | n/a | n/a$' <<<"$out"; check "skill row sums tokens, n/a cached and cost" $?
grep -q '^bare/t1/claude | 1 | 1/1 (100%) | 20.0 | 20.0 | n/a | n/a | n/a | n/a$' <<<"$out"; check "missing token fields print n/a not 0" $?
grep -q '^TOTAL | 3 ' <<<"$out"; check "total row" $?
grep -q 'skill/t1/codex' <<<"$out" && grep -q 'bare/t1/claude' <<<"$out"; check "mixed hosts are separate rows" $?
grep -q 'no built-in prices' <<<"$out"; check "no rates -> says so" $?

out2="$(run --rates "$T/rates.json" "$T/a.jsonl")"
grep -q '^skill/t1/codex .* | 0.0120$' <<<"$out2"; check "cost only with rates (4000*2+400*10)/1e6" $?
grep -q '^bare/t1/claude .* | n/a$' <<<"$out2"; check "no tokens -> cost n/a even with rates" $?

run "$T/empty.jsonl" >/dev/null 2>&1; rc=$?
[[ "$rc" == 2 ]]; check "empty file exits 2" $?
run "$T/blank.jsonl" >/dev/null 2>&1; rc=$?
[[ "$rc" == 2 ]]; check "blank-lines-only file exits 2" $?
run >/dev/null 2>&1; rc=$?
[[ "$rc" != 0 ]]; check "no args non-zero" $?
run "$T/missing.jsonl" >/dev/null 2>&1; rc=$?
[[ "$rc" != 0 ]]; check "unreadable file non-zero" $?
echo 'not json' > "$T/bad.jsonl"
run "$T/bad.jsonl" >/dev/null 2>&1; rc=$?
[[ "$rc" != 0 ]]; check "malformed row non-zero" $?
echo '{"in":1}' > "$T/badrates.json"
run --rates "$T/badrates.json" "$T/a.jsonl" >/dev/null 2>&1; rc=$?
[[ "$rc" != 0 ]]; check "rates without out refused" $?

if [[ "$fail" == 0 ]]; then echo "report-cost-selftest: $n ok"; exit 0; fi
echo "report-cost-selftest: $fail FAIL of $n" >&2; exit 1
