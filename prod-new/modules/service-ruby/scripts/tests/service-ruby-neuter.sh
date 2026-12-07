#!/usr/bin/env bash
# service-ruby-neuter.sh: proves every rule of service-ruby-check.sh is KILLED when neutered. For each rule named
# in the check's header, a copy of the check is made in which that rule stays REGISTERED (its code still runs)
# but its failures are dropped; the selftest cases of that rule (SELFTEST_RULE) must then go red. A rule whose
# neutering leaves its cases green is vacuously tested. Unregistering a rule would prove nothing, so it is not done.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
check="$here/scripts/service-ruby-check.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
rules="$(sed -n 's/^#   \([a-z][a-z-]*\)  .*/\1/p' "$check")"
[ -n "$rules" ] || { echo "neuter: no rules found in the header"; exit 1; }
jobs="${NEUTER_JOBS:-8}"
one() { # rule -> writes $work/res.<rule> = "killed|ALIVE <detail>"
  local r="$1" out rc n
  mkdir -p "$work/$r/scripts"
  python3 -I -B - "$check" "$work/$r/scripts/service-ruby-check.sh" "$r" <<'PY' || { echo "NEUTER BUG: cannot patch fail() for $r" >"$work/res.$r"; return; }
import sys
s = open(sys.argv[1]).read()
a = 'def fail(rule, why): fails.append("FAIL %s: %s" % (rule, why))'
if a not in s: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(a, 'def fail(rule, why):\n    if rule == %r: return\n    fails.append("FAIL %%s: %%s" %% (rule, why))' % sys.argv[3], 1))
PY
  chmod +x "$work/$r/scripts/service-ruby-check.sh"
  [ "$r" != module-json ] || { cp "$here/module.json" "$work/$r/" 2>/dev/null; cp -R "$here/template" "$work/$r/template"; }
  out="$(SERVICE_RUBY_CHECK="$work/$r/scripts/service-ruby-check.sh" SELFTEST_RULE="$r" bash "$here/scripts/tests/service-ruby-selftest.sh" 2>&1)"; rc=$?
  n="$(grep -c '^ok \|^FAIL ' <<<"$out")"
  if [ $rc -ne 0 ] && grep -q '^FAIL ' <<<"$out"; then echo "killed  $r" >"$work/res.$r"; else echo "ALIVE   $r (selftest rc=$rc, $n lines)" >"$work/res.$r"; fi
}
t0=$SECONDS; i=0
for r in $rules; do
  one "$r" &
  i=$((i + 1)); [ $((i % jobs)) -ne 0 ] || wait
done
wait
killed=0; alive=0
for r in $rules; do
  cat "$work/res.$r"
  if grep -q '^killed' "$work/res.$r"; then killed=$((killed + 1)); else alive=$((alive + 1)); fi
done
echo "service-ruby-neuter: $killed killed, $alive alive, $((SECONDS - t0))s"
[ "$alive" -eq 0 ]
