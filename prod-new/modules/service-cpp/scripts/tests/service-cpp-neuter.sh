#!/usr/bin/env bash
# shellcheck disable=SC2016
# service-cpp-neuter.sh: proves every rule of service-cpp-check.sh is KILLED when neutered. For each rule,
# a copy of the check is made in which that rule can never report a failure; the selftest, restricted to
# that rule's cases (SELFTEST_ONLY="^RULE ", a regex on the case's rule-and-label text), must then FAIL. A rule whose cases all stay green with the rule
# neutered guards nothing. Then a few single clauses of a rule are weakened in a copy and the rule's cases must go green-instead-of-red.
# Prints `neuter: N rules, K killed, M survived`; exit 0 only when M == 0. Manual lane (a maintainer runs it after editing a rule): it runs the selftest once per rule.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="$MOD/scripts/service-cpp-check.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/service-cpp-neuter.XXXXXX")"; trap 'rm -rf "$W"' EXIT
rules="$(awk '/^RULES = \[/{on=1} on{print} on&&/\]$/{exit}' "$CHECK" | grep -o '"[a-z-]*"' | tr -d '"' | sort -u)"
total=0; killed=0; survived=0
for r in $rules; do
  [ "$r" != self-count ] || continue   # self-count is judged by the check-level mutant below
  total=$((total + 1))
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
  out="$(SELFTEST_ONLY="^$r " SELFTEST_CHECK="$n" "$MOD/scripts/tests/service-cpp-selftest-core.sh" 2>&1)"; rc=$?
  cases="$(grep -c 'stayed green' <<<"$out")"
  if [ $rc -ne 0 ] && [ "$cases" -ge 1 ]; then killed=$((killed + 1)); echo "killed   $r ($cases case(s) went green-instead-of-red)"
  else survived=$((survived + 1)); echo "SURVIVED $r"; fi
done
# ---- check-level mutants: weaken ONE clause of one rule in a copy of the check; that rule's cases must then go green-instead-of-red
cm_total=0; cm_killed=0
cmut() { # CASE-PREFIX NAME OLD NEW
  cm_total=$((cm_total + 1)); local f="$W/cmut-$cm_total.sh"
  python3 -I -B - "$CHECK" "$f" "$3" "$4" <<'PY' || { echo "check mutant $2 did not apply" >&2; exit 2; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
assert s.count(old) == 1, "anchor missing or ambiguous"
open(dst, "w").write(s.replace(old, new, 1))
PY
  chmod +x "$f"
  out="$(SELFTEST_ONLY="^$1 " SELFTEST_CHECK="$f" "$MOD/scripts/tests/service-cpp-selftest-core.sh" 2>&1)"; rc=$?
  if [ $rc -ne 0 ] && grep -q -e 'stayed green' -e 'a crashing rule' <<<"$out"; then cm_killed=$((cm_killed + 1)); echo "killed   check mutant: $2"; else echo "SURVIVED check mutant: $2"; fi
}
cmut crash "self-count no longer requires the end markers" 'if r != "self-count" and r not in RAN_END:' 'if False:'
cmut zero-deps "a third-party row is allowed" 'if len(rows) > 1:' 'if False:'
cmut warnings "-Werror may sit anywhere" 'if common and common[-1] != "-Werror":' 'if False:'
cmut isolation "the network cut is no longer required" '("--network none", "cut the network"),' '("", "cut the network"),'
cmut recovery-rules "a re-seen id may be added in place" 'if "candidate.replay(event.id)" not in body or "candidate.add(" in body:' 'if False:'
cmut env-one-place "another file may read the environment" 'elif n:
            fail("env-one-place"' 'elif False:
            fail("env-one-place"'
cmut workflow-paths "a schedule is allowed" 'if re.search(r"^\s*schedule:|\bcron:", WF, re.M):' 'if False:'
cmut zones "the core may hold mutable state" 'if z == "core" and re.search(' 'if False and re.search('
cmut exhaustive-kind "the core default may return anything" 'if n != 1 or not re.search(r"default:\s*return std::unexpected\(DomainError::UnknownKind\);", code):' 'if n != 1:'
cmut hardening "the x86 flag is not compared" 'if x86 != ["-fcf-protection=full"]:' 'if False:'
echo "check mutants: $cm_total, $cm_killed killed"
[ "$cm_killed" -eq "$cm_total" ] || survived=$((survived + 1))
echo "neuter: $total rules, $killed killed, $survived survived"
[ "$survived" -eq 0 ] && [ "$total" -ge 25 ]
