#!/usr/bin/env bash
# service-dotnet-neuter.sh: proves every rule of service-dotnet-check.sh is KILLED when neutered. For each
# rule it makes a copy of the module whose check has that one rule's decorator replaced by a no-op, runs the
# selftest against the copy restricted to that rule's cases, and requires the selftest to go RED. A rule
# with no case, or whose cases stay green with the rule off, is a rule nobody tests. Hermetic, seconds.
set -uo pipefail
mod="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
rules="$(sed -n 's/^@rule("\([a-z-]*\)")$/\1/p' "$mod/scripts/service-dotnet-check.sh")"
[ -n "$rules" ] || { echo "service-dotnet-neuter: no rules parsed from the check"; exit 1; }
killed=0; survived=0
for r in $rules; do
  cp_="$work/m-$r"; mkdir "$cp_"
  (cd "$mod" && tar --exclude=bin --exclude=obj --exclude=.cache -cf - .) | (cd "$cp_" && tar -xf -)
  # the decorator line is the only thing changed: the rule function stays defined but is never registered
  python3 -I -B - "$cp_/scripts/service-dotnet-check.sh" "$r" <<'PYN'
import sys
p, r = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
tag = '@rule("%s")\n' % r
assert s.count(tag) == 1, "decorator not found exactly once"
open(p, "w", encoding="utf-8").write(s.replace(tag, "@(lambda f: f)\n"))
PYN
  out="$(SERVICE_DOTNET_ROOT="$cp_" SELFTEST_ONLY_RULE="$r" "$mod/scripts/tests/service-dotnet-selftest.sh" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && grep -q "^FAIL .*RED ($r:" <<<"$out"; then
    killed=$((killed + 1)); echo "killed   $r (its cases went red with the rule neutered)"
  else
    survived=$((survived + 1)); echo "SURVIVED $r (rc=$rc; selftest stayed green with the rule off)"
  fi
done
echo "service-dotnet-neuter: $killed killed, $survived survived"
[ "$survived" -eq 0 ]
