#!/usr/bin/env bash
# validate-demo-selftest.sh -- demos/validate-demo.sh in its `--local <dir>` mode, on fake in-tree demos.
# Cases: a healthy demo validates; a vacuous control (exits 0) is refused; a failing happy path is refused;
# a bad `--local` argument is exit 2; and a MUTANT of the script (the control assertion inverted) is caught by the
# vacuous-control case. Final line `<N> ok, <M> failed`; exit 0 / 1.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
vd="$here/../../demos/validate-demo.sh"
[[ -r "$vd" ]] || { echo "validate-demo-selftest: no $vd" >&2; exit 2; }
work="$(mktemp -d)" || exit 2
trap 'rm -rf "$work"' EXIT
ok=0 bad=0
check() { # check <name> <want-rc> <want-grep> <rc> <outfile>
  if [[ "$4" == "$2" ]] && grep -q -- "$3" "$5"; then ok=$((ok + 1)); echo "  ok    $1"; else bad=$((bad + 1)); echo "  FAIL  $1 (rc=$4, want $2 + '$3')"; sed 's/^/        /' "$5" | tail -n 8; fi
}
mkdemo() { # mkdemo <dir> <happy-rc> <control-rc>
  mkdir -p "$1"
  cat >"$1/run-demo.sh" <<EOS
#!/usr/bin/env bash
#   ./run-demo.sh                 the validated run; exits 0
#   FAKE_CONTROL=boom ./run-demo.sh   exits 1 (a fake control)
if [[ -n "\${FAKE_CONTROL:-}" ]]; then exit $3; fi
exit $2
EOS
  chmod +x "$1/run-demo.sh"
}
mkdemo "$work/good" 0 1;   bash "$vd" --local "$work/good" >"$work/o1" 2>&1;   check "healthy demo validates (local)" 0 "VALIDATED (local)" $? "$work/o1"
mkdemo "$work/vac" 0 0;    bash "$vd" --local "$work/vac" >"$work/o2" 2>&1;    check "a control that stays green is refused" 1 "NOT validated" $? "$work/o2"
mkdemo "$work/redhappy" 1 1; bash "$vd" --local "$work/redhappy" >"$work/o3" 2>&1; check "a red happy path is refused" 1 "NOT validated" $? "$work/o3"
bash "$vd" --local "$work/missing" >"$work/o4" 2>&1; check "a missing --local dir is exit 2" 2 "usage" $? "$work/o4"
bash "$vd" --local "$work/good" extra >"$work/o5" 2>&1; check "an extra argument is exit 2" 2 "usage" $? "$work/o5"
# MUTANT: invert the control assertion; the vacuous demo must now be wrongly ACCEPTED, which the case above forbids.
sed 's/if (( rc == 1 )); then/if (( rc != 1 )); then/' "$vd" >"$work/mutant.sh"
if cmp -s "$vd" "$work/mutant.sh"; then bad=$((bad + 1)); echo "  FAIL  mutant was not applied"; else
  bash "$work/mutant.sh" --local "$work/vac" >"$work/o6" 2>&1; rc=$?
  if [[ "$rc" == 0 ]]; then ok=$((ok + 1)); echo "  ok    mutant (inverted control check) accepts the vacuous demo, so the vacuous-control case is non-vacuous"; else bad=$((bad + 1)); echo "  FAIL  mutant was not distinguishable (rc=$rc)"; fi
  [[ "$rc" == 0 ]] && echo "MUTATION-RED: inverted-control-check"
fi
echo "$ok ok, $bad failed"
((bad == 0))
