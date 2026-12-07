#!/usr/bin/env bash
# opensearch-neuter.sh - proves the selftest kills every rule: for each rule id of the check, a scratch copy of the module has that ONE rule
# disabled (its findings are dropped) and the selftest is run on the copy; at least one case must go red. Prints `rules N, each killed: K`.
# Slow (one selftest per rule, about 10 s each): run it on demand, not in the default gate.
set -uo pipefail
MOD=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/os-neuter.XXXXXX"); trap 'rm -rf "$T"' EXIT
RULES=$(grep -o 'fail("[A-Z-]*"' "$MOD/scripts/opensearch-check.sh" | sed 's/fail("//; s/"//' | sort -u)
N=0; K=0
for r in $RULES; do
  N=$((N + 1)); d=$T/$r; mkdir -p "$d"; cp -R "$MOD/." "$d/"
  python3 -I - "$d/scripts/opensearch-check.sh" "$r" <<'PY'
import sys
p, r = sys.argv[1:3]
s = open(p).read()
a = "    def fail(rule, msg):\n"
assert a in s
open(p, "w").write(s.replace(a, a + "        if rule == %r: return\n" % r, 1))
PY
  out=$(SELFTEST_INNER=1 bash "$d/scripts/tests/opensearch-selftest.sh" 2>&1 | tail -n 1)
  if grep -qE ' [1-9][0-9]* failed' <<<"$out"; then K=$((K + 1)); echo "killed $r: $out"; else echo "SURVIVED $r: $out"; fi
done
echo "rules $N, each killed: $K"
[ "$N" -eq "$K" ]
