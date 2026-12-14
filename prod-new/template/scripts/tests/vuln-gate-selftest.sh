#!/usr/bin/env bash
# vuln-gate-selftest.sh -- prove scripts/vuln-gate.sh can FAIL: drives the real
# script against crafted grype reports and allowlists, both directions. Needs jq
# only (no scanner, no network). "Today" is pinned with VULN_GATE_TODAY.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/vuln-gate.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export VULN_GATE_TODAY=2026-06-15
fails=0

# match <id> <related-cve|""> <severity> <fix-state> <kev:0|1>
match() {
  local kev='[]'; [[ "$5" == 1 ]] && kev='[{"cve":"CVE-2020-0001"}]'
  local rel='[]'; [[ -n "$2" ]] && rel="[{\"id\":\"$2\"}]"
  printf '{"vulnerability":{"id":"%s","severity":"%s","fix":{"state":"%s","versions":["1.2.3"]},"knownExploited":%s},"relatedVulnerabilities":%s,"artifact":{"name":"pkg","version":"1.0.0"}}' "$1" "$3" "$4" "$kev" "$rel"
}
# report <valid:true|false> <match>...
report() {
  local valid=$1; shift; local m; m=$(IFS=,; echo "$*")
  printf '{"matches":[%s],"descriptor":{"db":{"status":{"valid":%s}}}}' "$m" "$valid"
}
# t <name> <want-rc> <report-file> <allowlist-content|"-" for none>
t() {
  local name=$1 want=$2 rep=$3 al=$4 rc=0
  if [[ "$al" == "-" ]]; then rm -f "$tmp/al"; else printf "$al" >"$tmp/al"; fi
  bash "$gate" "$rep" "$tmp/al" >"$tmp/out" 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n%s\n' "$name" "$want" "$rc" "$(head -5 "$tmp/out")" >&2; fails=$((fails+1))
  else printf 'ok    %s\n' "$name"; fi
}
report true >"$tmp/clean.json"
report true "$(match GHSA-aaaa-bbbb-cccc CVE-2025-1111 High fixed 0)" >"$tmp/high.json"
report true "$(match GHSA-aaaa-bbbb-cccc CVE-2025-1111 Critical not-fixed 1)" >"$tmp/kev.json"
report true "$(match GHSA-aaaa-bbbb-cccc CVE-2025-1111 High not-fixed 0)" >"$tmp/unfixed.json"
report true "$(match GHSA-aaaa-bbbb-cccc CVE-2025-1111 Medium fixed 0)" >"$tmp/medium.json"
report false >"$tmp/baddb.json"
printf 'not json' >"$tmp/garbage.json"
printf '{"descriptor":{"db":{"status":{"valid":true}}}}' >"$tmp/nomatches.json"

t clean-no-allowlist          0 "$tmp/clean.json"    -
t fixed-high-blocks           1 "$tmp/high.json"     -
t kev-critical-unfixed-blocks 1 "$tmp/kev.json"      -
t unfixed-high-only-warns     0 "$tmp/unfixed.json"  -
t medium-fixed-passes         0 "$tmp/medium.json"   -
t db-invalid-fails-closed     1 "$tmp/baddb.json"    -
t not-json-fails-closed       1 "$tmp/garbage.json"  -
t no-matches-array-fails      1 "$tmp/nomatches.json" -
t allow-by-primary-id         0 "$tmp/high.json" 'GHSA-aaaa-bbbb-cccc\tfix next sprint\t2026-07-01\n'
t allow-by-related-cve        0 "$tmp/high.json" 'CVE-2025-1111\tfix next sprint\t2026-07-01\n'
t allow-other-id-still-blocks 1 "$tmp/high.json" 'CVE-2025-9999\tunrelated\t2026-07-01\n'
t comments-and-blanks-ok      0 "$tmp/high.json" '# why\n\nCVE-2025-1111\tr\t2026-07-01\n'
t expiry-today-ok             0 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-06-15\n'
t expiry-30-days-ok           0 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-07-15\n'
t EXPIRED-entry-fails         1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-06-14\n'
t expired-fails-even-if-clean 1 "$tmp/clean.json" 'CVE-2025-1111\tr\t2026-06-14\n'
t missing-reason-fails        1 "$tmp/high.json" 'CVE-2025-1111\t\t2026-07-01\n'
t blank-reason-fails          1 "$tmp/high.json" 'CVE-2025-1111\t \t2026-07-01\n'
t missing-column-fails        1 "$tmp/high.json" 'CVE-2025-1111\t2026-07-01\n'
t extra-column-fails          1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-07-01\tx\n'
t expiry-31-days-fails        1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-07-16\n'
t expiry-not-a-date-fails     1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-02-30\n'
t expiry-garbage-fails        1 "$tmp/high.json" 'CVE-2025-1111\tr\tsoon\n'
t glob-id-fails               1 "$tmp/high.json" '*\tr\t2026-07-01\n'
t package-name-id-fails       1 "$tmp/high.json" 'golang.org/x/net\tr\t2026-07-01\n'
t duplicate-id-fails          1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-07-01\nCVE-2025-1111\tr\t2026-07-01\n'
t unused-entry-only-warns     0 "$tmp/clean.json" 'CVE-2025-1111\tr\t2026-07-01\n'
t one-bad-entry-poisons-run   1 "$tmp/high.json" 'CVE-2025-1111\tr\t2026-07-01\nCVE-2025-2222\t\t2026-07-01\n'

# allowlist-only mode (what check-fast runs): no report, no scanner.
c() { local name=$1 want=$2 al=$3 rc=0; printf "$al" >"$tmp/al"
  bash "$gate" --check-allowlist "$tmp/al" >"$tmp/out" 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); else printf 'ok    %s\n' "$name"; fi; }
c only-valid-ok          0 'CVE-2025-1111\tr\t2026-07-01\n'
c only-empty-ok          0 '# nothing allowed\n'
c only-expired-fails     1 'CVE-2025-1111\tr\t2026-06-14\n'
c only-no-reason-fails   1 'CVE-2025-1111\t\t2026-07-01\n'
c only-too-far-fails     1 'CVE-2025-1111\tr\t2026-12-01\n'
rc=0; bash "$gate" --check-allowlist "$tmp/does-not-exist" >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 0 ]] && echo "ok    only-absent-file-ok" || { echo "FAIL  only-absent-file-ok rc=$rc" >&2; fails=$((fails+1)); }

[[ "$fails" -eq 0 ]] || { echo "vuln-gate-selftest: $fails FAILED" >&2; exit 1; }
echo "vuln-gate-selftest: all passed"
