#!/usr/bin/env bash
# sqlserver-neuter.sh [RULE...] - for every rule the selftest has a case for, disable that rule in a COPY of the check (the NEUTER anchor line), assert the copy
# really differs from the original (applied), and run the selftest restricted to that rule against the copy: at least one case of the rule must turn RED
# (`FAIL [RULE]`). A rule whose disabling changes nothing is a vacuous rule. Refuses to run on the host like the selftest. Prints `N ok, M failed`.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
if [ ! -f /.dockerenv ] && [ -z "${CI:-}" ] && [ "${SQLSERVER_SELFTEST_HOST:-}" != 1 ]; then
  echo "REFUSED: run the neuter script in a container, like the selftest" >&2; exit 2
fi
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlserver-neuter.XXXXXX"); trap 'rm -rf "$T"' EXIT
if [ "$#" -gt 0 ]; then rules=("$@"); else mapfile -t rules < <(python3 -I -c '
import re, sys
seen = []
for r in re.findall(r"^ \(\x22[^\x22]*\x22, \x22([A-Z][A-Z-]+)\x22", open(sys.argv[1]).read(), re.M):
    if r not in seen: seen.append(r)
print("\n".join(seen))' "$HERE/sqlserver-selftest.sh"); fi
[ "${#rules[@]}" -gt 0 ] || { echo "no rules found"; exit 1; }
ok=0; bad=0
for r in ${rules[@]+"${rules[@]}"}; do
  c=$T/check-$r.sh
  python3 -I - "$MOD/scripts/sqlserver-check.sh" "$c" "$r" <<'PY' || { echo "FAIL [$r]: the neuter anchor is missing"; bad=$((bad+1)); continue; }
import sys
s = open(sys.argv[1]).read(); a = "NEUTER = set()  # neuter-anchor"
if s.count(a) != 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(a, 'NEUTER = {"%s"}  # neuter-anchor' % sys.argv[3]))
PY
  if cmp -s "$MOD/scripts/sqlserver-check.sh" "$c"; then echo "FAIL [$r]: neutering was not applied"; bad=$((bad+1)); continue; fi
  SQLSERVER_CHECK=$c SELFTEST_ONLY_RULE=$r bash "$HERE/sqlserver-selftest.sh" >"$T/out-$r.txt" 2>&1; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL \[$r\]" "$T/out-$r.txt"; then echo "ok   $r: disabled -> $(grep -c "^FAIL \[$r\]" "$T/out-$r.txt") case(s) RED"; ok=$((ok+1))
  else echo "FAIL [$r]: disabling the rule turned no case red (rc=$rc)"; bad=$((bad+1)); fi
done
echo "$ok ok, $bad failed"; [ "$bad" -eq 0 ]
