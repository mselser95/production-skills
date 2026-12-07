#!/usr/bin/env bash
# service-dotnet-neuter.sh: proves the selftest is not vacuous. For EACH rule of the check it keeps the rule
# REGISTERED and its name unchanged but makes its function return at once (finds nothing: the realistic failure of
# a silently broken rule), then requires the selftest, restricted to that rule's cases, to go RED on at least one
# of that rule's own cases. Then it breaks the bash WRAPPER five ways (exit code swallowed, directory argument
# ignored, wrong directory, --only ignored, the assembled gates copy neutered) and requires the wrapper cases to
# go RED. A mutation that was not applied, or a survivor, fails this script. Hermetic.
# shellcheck disable=SC2016  # the mutation texts are literal shell source, never expanded
set -uo pipefail
mod="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fresh() { rm -rf "$work/m"; mkdir "$work/m"; (cd "$mod" && tar --exclude=bin --exclude=obj --exclude=.cache -cf - .) | (cd "$work/m" && tar -xf -); }
killed=0; survived=0
rules="$(python3 -I -B -c 'import re,sys; print(" ".join(re.findall(r"^@rule\(\"([a-z-]+)\"\)", open(sys.argv[1]).read(), re.M)))' "$mod/scripts/service-dotnet-check.sh")"
for r in $rules; do
  fresh
  if ! python3 -I -B - "$work/m/scripts/service-dotnet-check.sh" "$r" <<'PYM'
import sys
p, r = sys.argv[1:3]
s = open(p).read()
head = '@rule("%s")\ndef _():\n' % r
if s.count(head) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(head, head + "    return\n", 1))
PYM
  then
    echo "FAIL neuter $r: mutation NOT APPLIED"; survived=$((survived + 1)); continue
  fi
  out="$(SERVICE_DOTNET_ROOT="$work/m" SELFTEST_ONLY_RULE="$r" bash "$mod/scripts/tests/service-dotnet-selftest.sh" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q "^FAIL .*-> RED ($r: "; then
    killed=$((killed + 1))
  else
    survived=$((survived + 1)); echo "SURVIVED rule $r (rc=$rc)"
  fi
done

wk=0; ws=0
wrapper_mutant() { # name, file, old, new, [text appended]
  fresh
  if ! python3 -I -B - "$work/m/$2" "$3" "$4" "${5:-}" <<'PYM'
import sys
p, old, new, tail = sys.argv[1:5]
s = open(p).read()
if old not in s:
    sys.exit(1)
open(p, "w").write(s.replace(old, new, 1) + tail)
PYM
  then
    echo "FAIL wrapper mutant $1: NOT APPLIED"; ws=$((ws + 1)); return
  fi
  out="$(SERVICE_DOTNET_ROOT="$work/m" SELFTEST_ONLY_RULE=wrapper bash "$mod/scripts/tests/service-dotnet-selftest.sh" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q "^FAIL wrapper"; then wk=$((wk + 1)); else ws=$((ws + 1)); echo "SURVIVED wrapper mutant $1 (rc=$rc)"; fi
}
C=scripts/service-dotnet-check.sh
wrapper_mutant "exit code swallowed" "$C" 'exec python3 -I -B -' 'python3 -I -B -' $'\nexit 0\n'
wrapper_mutant "directory argument ignored" "$C" '"$dir" "$here" "$manifest" "$only"' '"$here/template" "$here" "$manifest" "$only"'
wrapper_mutant "wrong directory" "$C" '"$dir" "$here" "$manifest" "$only"' '/tmp "$here" "$manifest" "$only"'
wrapper_mutant "--only ignored" "$C" 'only="$2"' 'only=""'
wrapper_mutant "assembled gate neutered" "template/gates/unit-check.sh" 'exec python3 -I -B -' 'python3 -I -B -' $'\nexit 0\n'

echo "service-dotnet-neuter: rules killed $killed, survived $survived; wrapper mutants killed $wk, survived $ws"
[ "$survived" -eq 0 ] && [ "$ws" -eq 0 ] && [ "$killed" -ge 24 ] && [ "$wk" -eq 5 ]
