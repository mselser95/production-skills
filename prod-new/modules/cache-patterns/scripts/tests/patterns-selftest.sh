#!/usr/bin/env bash
# patterns-selftest.sh -- hermetic proof that the cache-patterns module is intact AND that its static check can fail.
# Thin wrapper over patterns_selftest.py (one python process, no per-case fork). Each RED case breaks one guarded thing in a scratch
# copy of the real module, asserts the edit applied, and requires the check to print `FAIL <RULE>:` for the rule that guards it;
# each GREEN case makes an honest edit and requires `FAIL 0`. Also runs the module's vector tests and mutant tests (tests/test_patterns.py).
# Env: SELFTEST_ONLY=<regex> runs only the cases whose name matches and FAILS when it matches none;
#      SELFTEST_COUNT_ONLY=1 prints `would run: N ok, S skipped` from the same case list and the same preconditions, and runs nothing.
# Final line: `N ok, M failed, S skipped` (a skipped case is never counted as ok). Exit 0 none failed, 1 a case failed.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# MUTATION CASES (bash, before the python cases): one planted change per COPY of the gate (patterns_check.py); a scratch copy of the module
# carries one broken thing, the real gate must refuse it (FAIL <RULE>:) and the mutant must accept it. An anchor not found exactly once
# (or a mutant identical to the original) is a FAILURE, never a skip. Prints `MUTATION-RED: <name>` only from the caught branch.
mut_fail=0
mut_edit() { python3 -I -c 'import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
sys.exit(3) if s.count(old) != 1 or old == new else open(p, "w").write(s.replace(old, new, 1))' "$@"; }
mutant() { # <name> <rule> <gate anchor> <gate replacement> <fixture file (relative to the module)> <fixture old> <fixture new>
  local name="$1" rule="$2" anchor="$3" repl="$4" ffile="$5" fold="$6" fnew="$7" caught=0 mrc=0 d out_real out_mut
  d="$(mktemp -d "${TMPDIR:-/tmp}/patmut.XXXXXX")" || { echo "FAIL [mutation $name]: no scratch dir"; mut_fail=1; return 0; }
  cp -R "$here/../.." "$d/real" && cp -R "$here/../.." "$d/mut" || { echo "FAIL [mutation $name]: copy"; mut_fail=1; rm -rf "$d"; return 0; }
  if ! mut_edit "$d/real/$ffile" "$fold" "$fnew" || ! mut_edit "$d/mut/$ffile" "$fold" "$fnew"; then
    echo "FAIL [mutation $name]: fixture anchor not found exactly once"; mut_fail=1; rm -rf "$d"; return 0
  fi
  if ! mut_edit "$d/mut/scripts/patterns_check.py" "$anchor" "$repl"; then
    echo "FAIL [mutation $name]: gate anchor not found exactly once (or the mutant is identical to the original)"; mut_fail=1; rm -rf "$d"; return 0
  fi
  out_real="$(bash "$d/real/scripts/patterns-check.sh" --root "$d/real/" --only "$rule" 2>&1)"
  out_mut="$(bash "$d/mut/scripts/patterns-check.sh" --root "$d/mut/" --only "$rule" 2>&1)"; mrc=$?
  grep -q "$rule:" <<<"$out_real" || { echo "FAIL [mutation $name]: the real gate does not refuse the fixture"; mut_fail=1; rm -rf "$d"; return 0; }
  # the mutant must RUN to the gate's own pass summary: rc 0, "patterns-check: FAIL 0", the rule absent (a crash is not a catch)
  [[ $mrc -eq 0 ]] && grep -qx 'patterns-check: FAIL 0' <<<"$out_mut" && ! grep -q "$rule:" <<<"$out_mut" && caught=1
  if ((caught)); then echo "MUTATION-RED: $name"; else echo "FAIL [mutation $name not RED]: the mutant gate still refuses it"; mut_fail=1; fi
  rm -rf "$d"
}
# 1. the unregistered-subject refusal dropped -> a pattern naming a subject that is not registered would pass
mutant subject-unregistered-passes SUBJECT 'out.append("SUBJECT: subject %s is named by patterns.tsv and not registered in SUBJECTS" % s)' 'pass' patterns/ref/patterns.py '"lease": LeaseFlight, ' ''
# 2. the registered-but-unnamed refusal dropped -> a ghost subject nothing names would pass
mutant subject-ghost-passes SUBJECT 'out.append("SUBJECT: subject %s is registered and no pattern names it" % s)' 'pass' patterns/ref/patterns.py '"swr": StaleCache,' '"swr": StaleCache, "ghost": CacheAside,'
# 3. the vector-without-a-test refusal dropped -> a vector no test names would pass
mutant untested-vector-passes TESTS 'out.append("TESTS: vector %s is named by no test file" % i)' 'pass' patterns/tests/test_patterns.py "'aside.miss-fills-then-hits'" "'aside.miss-fills-then-hit'"
[[ $mut_fail -eq 0 ]] || { echo "patterns-selftest: a mutation case failed"; exit 1; }
exec python3 -I -B "$here/patterns_selftest.py" "$@"
