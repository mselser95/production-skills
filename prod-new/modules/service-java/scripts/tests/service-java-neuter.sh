#!/usr/bin/env bash
# shellcheck disable=SC2016
# service-java-neuter.sh: proves every rule of service-java-check.sh is KILLED when neutered. For each rule,
# a copy of the check is made in which that rule can never report a failure; the selftest, restricted to
# that rule's cases (SELFTEST_ONLY), must then FAIL. A rule whose cases all stay green with the rule
# neutered guards nothing. Prints `neuter: N rules, K killed, M survived`; exit 0 only when M == 0.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="$MOD/scripts/service-java-check.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/service-java-neuter.XXXXXX")"; trap 'rm -rf "$W"' EXIT
mapfile_rules() { awk '/^RULES = \[/{on=1} on{print} on&&/\]$/{exit}' "$CHECK" | grep -o '"[a-z-]*"' | tr -d '"'; }
rules="$(mapfile_rules | sort -u)"
total=0; killed=0; survived=0
for r in $rules; do
  total=$((total + 1))
  # neuter: the fail() helper drops every report of rule $r
  n="$W/check-$r.sh"
  python3 -I -B - "$CHECK" "$n" "$r" <<'PY' || { echo "neuter: could not neuter $r" >&2; exit 2; }
import sys
src, dst, rule = sys.argv[1:4]
s = open(src).read()
anchor = "def fail(rule, why):\n"
assert anchor in s, "fail() anchor missing"
s = s.replace(anchor, anchor + "    if rule == %r:\n        return\n" % rule, 1)
open(dst, "w").write(s)
PY
  chmod +x "$n"
  if cmp -s "$CHECK" "$n"; then echo "neuter: the edit for $r did not apply" >&2; exit 2; fi
  # the neutered copy must not be a no-op: it must still be green on the template
  out="$(SELFTEST_ONLY="$r" SELFTEST_CHECK="$n" "$MOD/scripts/tests/service-java-selftest.sh" 2>&1)"; rc=$?
  cases="$(grep -c 'stayed green' <<<"$out")"
  if [ $rc -ne 0 ] && [ "$cases" -ge 1 ]; then killed=$((killed + 1)); echo "killed   $r ($cases case(s) went green-instead-of-red)"
  else survived=$((survived + 1)); echo "SURVIVED $r"; fi
done
# ---- the shipped check (gates/unit-check.sh) must not be mutable: each wrapper mutant turns the selftest RED
wm_total=0; wm_killed=0
wmut() { # NAME OLD NEW  (patch a copy of the shipped script; the selftest's `shipped` cases must then FAIL)
  wm_total=$((wm_total + 1)); local f="$W/wrapper-$wm_total.sh"
  python3 -I -B - "$MOD/template/gates/unit-check.sh" "$f" "$2" "$3" <<'PY' || { echo "wrapper mutant $1 did not apply" >&2; exit 2; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
assert old in s, "anchor missing"
open(dst, "w").write(s.replace(old, new, 1))
PY
  chmod +x "$f"
  out="$(SELFTEST_ONLY=shipped SELFTEST_SHIPPED="$f" "$MOD/scripts/tests/service-java-selftest.sh" 2>&1)"; rc=$?
  if [ $rc -ne 0 ] && grep -q '^FAIL shipped:' <<<"$out"; then wm_killed=$((wm_killed + 1)); echo "killed   wrapper mutant: $1"; else echo "SURVIVED wrapper mutant: $1"; fi
}
wmut "swallows the failure exit code" 'sys.exit(0 if not fails else 1)
PY' 'sys.exit(0)
PY'
wmut "ignores its directory argument" 'if [ -n "$dir" ]; then d="$dir"; elif' 'if false; then d="$dir"; elif'
wmut "reads another directory by default" 'else d="$here"; fi' 'else d="$here/.."; fi'
wmut "--only ignored" 'only="$2"; shift 2' 'only=""; shift 2'
wmut "--manifest ignored" '--manifest) manifest=1; shift ;;' '--manifest) manifest=0; shift ;;'
wmut "prints ok whatever happened" 'print("service-java-check: ok" if not fails else' 'print("service-java-check: ok" if True else'
echo "wrapper mutants: $wm_total, $wm_killed killed"
[ "$wm_killed" -eq "$wm_total" ] || survived=$((survived + 1))
echo "neuter: $total rules, $killed killed, $survived survived"
[ "$survived" -eq 0 ] && [ "$total" -ge 20 ]
