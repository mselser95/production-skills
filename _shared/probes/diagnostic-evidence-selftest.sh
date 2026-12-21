#!/usr/bin/env bash
# diagnostic-evidence-selftest.sh -- a FAIL row must name its defect.
#
# The `lint` row used to discard golangci-lint's output (`>/dev/null 2>&1`) and
# report "reported issues"; the `vuln-scan` row kept only the "affected by N
# vulnerabilities" line. Both sent the reader off to re-run the tool to learn
# what was wrong -- and a stale cache or environment fault looked identical to a
# finding. This lifts both rows' real code by anchor and drives them with fake
# tools:
#   A  lint FAIL carries the first issue lines (file:line:col)
#   B  lint FAIL with no parseable issue carries the last non-noise line
#   C  vuln-scan FAIL carries the called-vulnerability IDs
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe=""
for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do [[ -f "$c" ]] && { probe="$c"; break; }; done
[[ -n "$probe" ]] || { echo "diagnostic-evidence-selftest: FAIL -- cannot locate verify-standard.sh" >&2; exit 1; }
lift() { # lift <start-regex> <end-regex>
  LIFT_S="$1" LIFT_E="$2" awk '$0 ~ ENVIRON["LIFT_S"] {on=1} on{print} on && $0 ~ ENVIRON["LIFT_E"] {seen=1; exit} END{exit seen ? 0 : 1}' "$probe"
}
lint_block="$(lift '^if have golangci-lint \|\| ' '^else row "lint" FAIL "golangci-lint not installed"; fi$')" || { echo "diagnostic-evidence-selftest: FAIL -- lint block anchors gone" >&2; exit 1; }
vuln_block="$(lift '^if \[\[ -x "\$\(gobin\)/govulncheck" \]\] \|\| have govulncheck; then$' '^else row "vuln-scan" FAIL "govulncheck not installed')" || { echo "diagnostic-evidence-selftest: FAIL -- vuln block anchors gone" >&2; exit 1; }

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"; cd "$work" || exit 2
have() { command -v "$1" >/dev/null 2>&1; }
gobin() { echo "$work/bin"; }
toolchain_note() { echo "(under test)"; }
ROW=""; row() { ROW="$1|$2|$3"; }
failures=0; CASES=0
expect() { # expect <label> <verdict> <substring>
  if [[ "${ROW#*|}" != "$2|"* ]] || ! grep -qF -- "$3" <<<"$ROW"; then
    echo "  FAIL $1: want $2 containing '$3', got: ${ROW:-<none>}" >&2; failures=$((failures+1)); return; fi
  CASES=$((CASES+1)); echo "  ok   $1"
}
fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$work/bin/$1"; chmod +x "$work/bin/$1"; }

echo "A. lint FAIL carries the first issue lines"
fake golangci-lint 'printf "level=warning msg=noise\ninternal/a/a.go:10:3: unused variable x (unused)\ninternal/b/b.go:7:1: exported thing should have comment (revive)\n6 issues:\n" ; exit 1'
eval "$lint_block"; expect "A names the first issue" FAIL "internal/a/a.go:10:3"
expect "A names the second" FAIL "internal/b/b.go:7:1"

echo "B. lint FAIL with no parseable issue still says something"
fake golangci-lint 'printf "level=warning msg=noise\nERRO Running error: context loading failed\n" ; exit 3'
eval "$lint_block"; expect "B carries the last non-noise line" FAIL "context loading failed"

echo "C. vuln-scan FAIL carries the called-vulnerability IDs"
fake govulncheck 'printf "=== Symbol Results ===\n\nVulnerability #1: GO-2024-1111\n    desc\nVulnerability #2: GO-2025-2222\n\nYour code is affected by 2 vulnerabilities.\n" ; exit 3'
eval "$vuln_block"; expect "C lists both IDs" FAIL "GO-2024-1111 GO-2025-2222"

echo "M. mutation cases: one planted change per copy of the probe; the key fixture must go RED"
mutblock() { # name old new start-regex end-regex -> sets MBLOCK to the mutated copy's lifted block; FAIL when the anchor misses
  local m="$work/mut-$1.sh"
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$m"; then
    echo "  FAIL mutation '$1': anchor not found exactly once" >&2; failures=$((failures+1)); return 1
  fi
  local keep="$probe"; probe="$m"; MBLOCK="$(lift "$4" "$5")"; local lrc=$?; probe="$keep"
  [[ $lrc -eq 0 ]] || { echo "  FAIL mutation '$1': block anchors gone in the copy" >&2; failures=$((failures+1)); return 1; }
}
LINT_S='^if have golangci-lint \|\| '; LINT_E='^else row "lint" FAIL "golangci-lint not installed"; fi$'
VULN_S='^if \[\[ -x "\$\(gobin\)/govulncheck" \]\] \|\| have govulncheck; then$'; VULN_E='^else row "vuln-scan" FAIL "govulncheck not installed'
mutred() { # name want-row : RED only when the mutant's row is EXACTLY the degraded FAIL row (an empty or stale row, i.e. a crashed mutant, is never RED)
  if [[ -n "$ROW" && "$ROW" == "$2" ]]; then CASES=$((CASES+1)); echo "MUTATION-RED: $1"; else echo "  FAIL mutation '$1' not RED: row is [${ROW:-<none>}], wanted [$2]" >&2; failures=$((failures+1)); fi
}
# 1. only ONE issue line captured (head -3 -> head -1) -> fixture A loses its second file:line:col
fake golangci-lint 'printf "level=warning msg=noise\ninternal/a/a.go:10:3: unused variable x (unused)\ninternal/b/b.go:7:1: exported thing should have comment (revive)\n6 issues:\n" ; exit 1'
mutblock lint-issues-dropped 'head -3 | cut -c1-120' 'head -1 | cut -c1-120' "$LINT_S" "$LINT_E" && { ROW=""; eval "$MBLOCK"; mutred lint-issues-dropped "lint|FAIL|golangci-lint reported issues: internal/a/a.go:10:3: unused variable x (unused)"; }
# 2. the fallback only fires when issues WERE found (|| -> &&) -> fixture B loses the last non-noise line
fake golangci-lint 'printf "level=warning msg=noise\nERRO Running error: context loading failed\n" ; exit 3'
mutblock lint-fallback-dropped '[[ -n "$lint_first" ]] || lint_first=$(' '[[ -n "$lint_first" ]] && lint_first=$(' "$LINT_S" "$LINT_E" && { ROW=""; eval "$MBLOCK"; mutred lint-fallback-dropped "lint|FAIL|golangci-lint reported issues: <no output captured>"; }
# 3. the vulnerability IDs no longer appended -> fixture C names only the count
fake govulncheck 'printf "=== Symbol Results ===\n\nVulnerability #1: GO-2024-1111\n    desc\nVulnerability #2: GO-2025-2222\n\nYour code is affected by 2 vulnerabilities.\n" ; exit 3'
mutblock vuln-ids-dropped '${vuln_ids:+ [$vuln_ids]}' '' "$VULN_S" "$VULN_E" && { ROW=""; eval "$MBLOCK"; mutred vuln-ids-dropped "vuln-scan|FAIL|Your code is affected by 2 vulnerabilities. (under test)"; }

if [[ "$failures" -ne 0 ]]; then echo "diagnostic-evidence-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "diagnostic-evidence-selftest: PASS -- ${CASES} case(s) against the probe's real lint and vuln-scan rows"
