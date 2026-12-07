#!/usr/bin/env bash
# service-php-neuter.sh: proves every rule of the check is KILLED by the selftest. For each rule name the check lists, the
# check runs with that rule neutered (still registered and executed, reporting nothing) and the selftest cases of that
# rule must then FAIL; a rule whose neutering leaves its cases green is protected by no case.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
rules="$(python3 -I -B "$here/scripts/service-php-check.py" "$d" --list-rules)"
bad=0; n=0
for r in $rules; do
  [ "$r" = manifest ] && [ ! -f "$here/module.json" ] && continue
  n=$((n + 1))
  out="$(ONLY_RULE="$r" NEUTER="$r" bash "$here/scripts/tests/service-php-selftest.sh" 2>&1)"
  f="$(tail -1 <<<"$out" | sed -n 's/.* ok, \([0-9]*\) failed/\1/p')"
  if [ "${f:-0}" -ge 1 ]; then echo "killed   $r ($f case(s) went red when neutered)"; else echo "SURVIVES $r (neutered, its cases stayed green or none exist)"; bad=$((bad + 1)); fi
done
echo "neuter: $((n - bad)) of $n rules killed, $bad surviving"
[ "$bad" -eq 0 ]
