#!/usr/bin/env bash
# resilience-patterns-selftest.sh -- hermetic proof that the resilience-patterns module is intact, that its static check can fail, and that
# its Go and Python suites can fail. Thin wrapper over resilience_patterns_selftest.py (one python process).
#  1. every static rule is broken once in a scratch copy and must print `FAIL <RULE>:` (restricted to that rule); honest edits must stay `FAIL 0`;
#  2. both suites run clean on the real reference; each guarded behaviour of the reference is then mutated (jitter removed, budget unlimited,
#     gate always true, child deadline not clipped, threshold off by one, breaker never open, two probes, limit + 1, shed limit + 1, hedge on a
#     non-idempotent call, loser not cancelled, empty hedge budget honoured) and the NAMED test must go red; a control (unmutated) and a no-op
#     mutation (a comment) must stay green, so the harness cannot pass by failing everything;
#  3. promtool check/test of the alerts when `promtool` is on PATH (else skipped, never counted ok).
# WHERE IT RUNS: the Go and Python parts use the `go` and `python3` on PATH. service-go and service-python pin no test image of their own,
# so run this inside the CI image (`ps-ci`), never with the host's toolchains; a case whose tool is missing is SKIPPED, not ok.
# Env: SELFTEST_ONLY=<regex> runs only the cases whose name matches and FAILS when it matches none;
#      SELFTEST_COUNT_ONLY=1 prints `would run: N ok, S skipped` from the same case list and the same preconditions, and runs nothing.
# Final line: `N ok, M failed, S skipped`. Exit 0 none failed, 1 a case failed.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# MUTATION CASES (skipped when SELFTEST_ONLY / SELFTEST_COUNT_ONLY narrows the run): one planted change per COPY of the module. The copy is
# staged in the case's own root ($mt/m-<name>/mod) and its OWN selftest runs there against its OWN check, so no relative path reaches another
# copy. The anchor must hit exactly once, the mutant must differ from the original and pass py_compile (else FAIL). The case that guards the rule
# must print EXACTLY <real-want> on the real check and EXACTLY <mut-want> (case line + summary line, rc 0 and rc 1) on the mutant.
if [[ -z "${SELFTEST_ONLY:-}" && -z "${SELFTEST_COUNT_ONLY:-}" ]]; then
  mt="$(mktemp -d "${TMPDIR:-/tmp}/rp-mut.XXXXXX")" || exit 1
  trap 'rm -rf "$mt"' EXIT
  mbad=0
  mutant() { # name old new case-regex real-want mut-want
    local md="$mt/m-$1" cp="mod/scripts/resilience_patterns_check.py" r m rrc mrc
    mkdir -p "$md/real" "$md/mut"
    cp -R "$here/../.." "$md/real/mod"; cp -R "$here/../.." "$md/mut/mod"
    if ! OLD="$2" NEW="$3" F="$md/mut/$cp" python3 -I -B -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(f,"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/real/$cp" "$md/mut/$cp"; then
      echo "FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)" >&2; mbad=$((mbad+1)); return 0
    fi
    python3 -I -B -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[1] + ".pyc-check", doraise=True)' "$md/mut/$cp" 2>/dev/null \
      || { echo "FAIL [mutation $1]: the mutant does not parse" >&2; mbad=$((mbad+1)); return 0; }
    r="$(SELFTEST_ONLY="$4" python3 -I -B "$md/real/mod/scripts/tests/resilience_patterns_selftest.py" 2>&1)"; rrc=$?
    m="$(SELFTEST_ONLY="$4" python3 -I -B "$md/mut/mod/scripts/tests/resilience_patterns_selftest.py" 2>&1)"; mrc=$?
    if [[ "$rrc:$r" == "0:$5" && "$mrc:$m" == "1:$6" ]]; then echo "MUTATION-RED: $1"
    else echo "FAIL [mutation $1 not RED]: real rc=$rrc '$r' want '$5'; mutant rc=$mrc '$m' want '$6'" >&2; mbad=$((mbad+1)); fi
  }
  # 1. the retry site stops being required to consult the idempotency gate
  mutant retry-gate-not-required 'if not any(GATE.search(x) for x in lines[i + 1:i + 9]):' 'if False:' '^RETRYSITE: Go retry site stops consulting the gate$' \
    "ok   RETRYSITE: Go retry site stops consulting the gate
1 ok, 0 failed, 0 skipped" \
    "FAIL RETRYSITE: Go retry site stops consulting the gate: expected FAIL RETRYSITE, got []
0 ok, 1 failed, 0 skipped"
  # 2. the unbounded-loop pattern never fires
  mutant unbounded-never-fires 'if pat.search(ln):
                fail("UNBOUNDED"' 'if False:
                fail("UNBOUNDED"' '^UNBOUNDED: Go loop with no bound$' "ok   UNBOUNDED: Go loop with no bound
1 ok, 0 failed, 0 skipped" \
    "FAIL UNBOUNDED: Go loop with no bound: expected FAIL UNBOUNDED, got []
0 ok, 1 failed, 0 skipped"
  # 3. a go.mod require is no longer refused
  mutant hermetic-require-allowed 'if re.search(r"^\s*require\b", gm, re.M):' 'if False:' '^HERMETIC: go.mod grows a dependency$' "ok   HERMETIC: go.mod grows a dependency
1 ok, 0 failed, 0 skipped" \
    "FAIL HERMETIC: go.mod grows a dependency: expected FAIL HERMETIC, got []
0 ok, 1 failed, 0 skipped"
  rm -rf "$mt"; trap - EXIT
  (( mbad == 0 )) || { echo "resilience-patterns-selftest: $mbad mutation case(s) FAIL" >&2; exit 1; }
fi
exec python3 -I -B "$here/resilience_patterns_selftest.py" "$@"
