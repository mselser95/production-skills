#!/usr/bin/env bash
# service-rust-neuter.sh: proves every rule of service-rust-check.sh is KILLED when neutered. For each rule a copy of the check is made in
# which that rule can never report a failure; the selftest, restricted to that rule's cases (SELFTEST_ONLY="^RULE "), must then FAIL (its
# mutation cases go green-instead-of-red). A rule whose cases all stay green with the rule neutered guards nothing. Then a few single
# clauses of a rule are weakened in a copy and that rule's cases must fail too.
# Prints `neuter: N rules, K killed, M survived`; exit 0 only when M == 0. Manual lane (a maintainer runs it after editing a rule): it runs
# the selftest once per rule and once per clause.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
CHECK="$MOD/scripts/service-rust-check.sh"
BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(mktemp -d "$BASE/service-rust-neuter.XXXXXX")"
cleanup() { case $W in "$BASE"/service-rust-neuter.*) rm -rf -- "${W:?}" ;; esac; }
trap cleanup EXIT
rules="$(python3 -I -B -c 'import re,sys; m=re.search(r"RULES = \[(.*?)\]", open(sys.argv[1]).read(), re.S); print(" ".join(re.findall(r"\"([a-z-]+)\"", m.group(1))))' "$CHECK")"
total=0; killed=0; survived=0
for r in $rules; do
  [ "$r" != self-count ] || continue   # self-count is judged by its own case (a crashing rule)
  total=$((total + 1))
  n="$W/check-$r.sh"
  python3 -I -B - "$CHECK" "$n" "$r" <<'PY' || { echo "neuter: could not neuter $r" >&2; exit 2; }
import sys
src, dst, rule = sys.argv[1:4]
s = open(src).read()
anchor = "def fail(rule, why):\n"
assert s.count(anchor) == 1, "fail() anchor missing"
open(dst, "w").write(s.replace(anchor, anchor + "    if rule == %r:\n        return\n" % rule, 1))
PY
  chmod +x "$n"
  if cmp -s "$CHECK" "$n"; then echo "neuter: the edit for $r did not apply" >&2; exit 2; fi
  out="$(SELFTEST_ONLY="^$r " SELFTEST_CHECK="$n" bash "$HERE/service-rust-selftest.sh" 2>&1)"; rc=$?
  cases="$(grep -c '^FAIL .*\(expected RED\|should stay green\)' <<<"$out")"
  if [ $rc -ne 0 ] && [ "$cases" -ge 1 ]; then killed=$((killed + 1)); echo "killed   $r ($cases case(s) went green-instead-of-red)"
  else survived=$((survived + 1)); echo "SURVIVED $r"; fi
done
# ---- clause mutants: weaken ONE clause of one rule in a copy of the check; that rule's cases must then fail
cm_total=0; cm_killed=0
cmut() { # RULE NAME OLD NEW
  cm_total=$((cm_total + 1)); local f="$W/cmut-$cm_total.sh" out rc
  python3 -I -B - "$CHECK" "$f" "$3" "$4" <<'PY' || { echo "clause mutant $2 did not apply" >&2; exit 2; }
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
assert s.count(old) == 1, "anchor missing or ambiguous: %r" % old[:50]
open(dst, "w").write(s.replace(old, new, 1))
PY
  chmod +x "$f"
  out="$(SELFTEST_ONLY="^$1 " SELFTEST_CHECK="$f" bash "$HERE/service-rust-selftest.sh" 2>&1)"; rc=$?
  if [ $rc -ne 0 ] && [ "$(grep -c '^FAIL .*\(expected RED\|should stay green\)' <<<"$out")" -ge 1 ]; then cm_killed=$((cm_killed + 1)); echo "killed   clause mutant: $2"; else echo "SURVIVED clause mutant: $2"; fi
}
cmut wrapper-shape "the read-only unit mount is no longer required" "('-v \"\$unit:/work:ro\"', \"the unit is mounted read-only\"),"  "('', \"the unit is mounted read-only\"),"
cmut wrapper-shape "the exit code is no longer judged" 'if not w.rstrip().endswith(' 'if False and not w.rstrip().endswith('
cmut gates-wired "the gates order is not compared" 'if not g or g[0] != ["rules", "gate-fmt", "gate-clippy", "gate-build", "gate-test", "audit"]:' 'if False:'
cmut audit-gate "a waiver list may be non-empty" 'if adv.get("ignore"):' 'if False:'
cmut tests-judged "the floor may be zero" 'if not m or int(m.group(1)) < 1:' 'if False:'
cmut workflow-shape "a schedule is allowed" 'if re.search(r"^\s*schedule:|\bcron:", c, re.M):' 'if False:'
cmut workflow-shape "an action may be unpinned" 'if not re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}", u):' 'if False:'
cmut recovery-rules "a skipped entry is allowed" 'if re.search(r"\bcontinue\b|unwrap_or|' 'if False and re.search(r"\bcontinue\b|unwrap_or|'
cmut recovery-rules "readiness may be a negative test" 'if "self.recovery.load(Ordering::SeqCst) == RecoveryState::Recovered.code()" not in rd_:' 'if False:'
cmut container-starts "a docker run outside the wrapper is allowed" 'if rel != "gates/in-rust.sh":
                    fail("container-starts", "%s:%d starts a container' 'if False:
                    fail("container-starts", "%s:%d starts a container'
cmut image-lock "a tag without a digest is allowed" 'if not m:
        fail("image-lock", "BASE_IMAGE must be' 'if False:
        fail("image-lock", "BASE_IMAGE must be'
echo "clause mutants: $cm_total, $cm_killed killed"
[ "$cm_killed" -eq "$cm_total" ] || survived=$((survived + 1))
echo "neuter: $total rules, $killed killed, $survived survived"
[ "$survived" -eq 0 ] && [ "$total" -ge 14 ]
