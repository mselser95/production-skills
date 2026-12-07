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
# the pins of OTHER files: every `X.hexdigest() != "<sha256>"` condition is neutered one at a time (it can no longer fire); a case must go red
NP=$(grep -c 'hexdigest() != "[0-9a-f]\{64\}"' "$MOD/scripts/opensearch-check.sh")
for i in $(seq 1 "$NP"); do
  N=$((N + 1)); d=$T/pin$i; mkdir -p "$d"; cp -R "$MOD/." "$d/"
  python3 -I - "$d/scripts/opensearch-check.sh" "$i" <<'PY'
import re, sys
p, n = sys.argv[1], int(sys.argv[2])
s = open(p).read()
ms = list(re.finditer(r'hexdigest\(\) != "[0-9a-f]{64}"', s))
m = ms[n - 1]
open(p, "w").write(s[:m.end()] + " and False" + s[m.end():])
PY
  out=$(SELFTEST_INNER=1 bash "$d/scripts/tests/opensearch-selftest.sh" 2>&1 | tail -n 1)
  if grep -qE ' [1-9][0-9]* failed' <<<"$out"; then K=$((K + 1)); echo "killed pin #$i: $out"; else echo "SURVIVED pin #$i: $out"; fi
done
echo "rules $N, each killed: $K"
[ "$N" -eq "$K" ]
