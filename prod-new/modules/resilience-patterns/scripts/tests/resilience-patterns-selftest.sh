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
exec python3 -I -B "$here/resilience_patterns_selftest.py" "$@"
