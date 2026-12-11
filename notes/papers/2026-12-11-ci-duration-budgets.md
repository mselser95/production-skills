# Keeping CI duration budgets honest (2026-12-11)

Question: the repo's budget (`benchmarks/time-budget.tsv`, `benchmarks/selftest-weights.tsv`, rule R37) was kept from host
measurements that swung 57-114 s for one suite; many rows are stale. How do others measure duration robustly and keep a budget true?

## Sources (all read 2026-12-11)
1. Google Testing Blog, "Flaky Tests at Google and How We Mitigate Them" (2016),
   https://testing.googleblog.com/2016/05/flaky-tests-at-google-and-how-we.html. About 1.5% of test runs are flaky; a flaky
   result is the same code both passing and failing. Longer and bigger tests flake more, and the cheap mitigations are measured
   ones: rerun-on-fail, and a monitor that quarantines a test once its measured flakiness crosses a limit.
   Lesson: the limit is enforced from a machine-collected rate, never from someone's recollection.
2. Google Testing Blog, "Test Sizes" (2010), https://testing.googleblog.com/2010/12/test-sizes.html. Tests are
   classed small / medium / large, each with a fixed time ceiling (the comments still argue over whether 60 s for small is too
   generous). The class is a contract with the infrastructure, not a label.
3. Winters, Manshreck, Wright, "Software Engineering at Google", ch. 11 "Testing Overview",
   https://abseil.io/resources/swe-book/html/ch11.html. Sizes are defined by the resources a test consumes (process, machine,
   anywhere), and "in some cases ... encoded as constraints the testing infrastructure can enforce". A slow or nondeterministic
   suite "becomes a roadblock to productivity": the budget is enforced mechanically, and by the tool that runs the test.
4. Bazel docs, "Common definitions" (test `size` / `timeout`) and "Test encyclopedia",
   https://bazel.build/reference/be/common-definitions and https://bazel.build/reference/test-encyclopedia. `size` (small 1 min,
   medium 5, large 15, enormous 60 by default timeout) derives the timeout; `timeout` can be set explicitly; `--test_timeout` is an
   override "when manually running under conditions that are known to be slow" -- slow-environment allowances are a runtime flag,
   not an edit to the declared budget. The runner itself kills the test at the ceiling.
5. Primary data: this repo's own CI, `gh api repos/mselser95/production-skills/actions/runs/<id>/jobs` and the
   `shard-<i>` / `fast-lines` artifacts of the last 5 master pushes (48848331851 ... 48841014987). Findings: (a) the run-once
   `results.tsv` of every job already carries a per-suite `duration_ms`, so per-suite CI timing needs no step parsing (steps only give
   the shard step, `make selftests, shard i of 8`, one number for ~20 suites); (b) `actions/runs/<id>/timing` returns `total_ms: 0`
   for this public repo's jobs, so it is useless here; (c) across those 5 runs the max/min ratio of a suite's duration has median 1.31
   and only 3 of 108 suites exceed 2x (worst: infra-terraform 15-38 s), i.e. a CI median is a stable estimator on one runner class.

## What it means for this repo
- Industry practice has three parts: the budget is a declared class, the measurement is automatic and taken where the test
  really runs, and the runner enforces. Our budget is declared and enforced (time-budget-check.py), but the NUMBERS in the rows were
  copied from host runs, so they drift when a suite changes (a suite goes parallel, the row stays) and host load inflates them.
- CI gives a free, machine-measured, same-runner-class series per suite: the evidence lines. A median over N runs absorbs the
  occasional 2x outlier (the mean would not: see the selftest's 20/21/90 case).
- Cost of a stale row is asymmetric: a row far ABOVE reality hides a regression up to the row; a row far BELOW makes CI warn on
  every run and trains people to ignore the warning.

## PoC
`scripts/ci-durations.py` (stdlib; `--fixture` for hermetic use) reports per name: CI median, weights row, budget row, and
STALE / MISSING when a row is off by more than 1.5x AND more than 5 s. `scripts/tests/ci-durations-selftest.sh`: 11 ok, with a
mutation (comparison removed -> stale row reported ok).

Live run over the last 5 master pushes (read-only), 158 names: 113 ok, 45 STALE, 0 MISSING. Largest ratios (CI median vs row):
- `_shared/probes/shard-selftest.sh`: CI 26.6 s, weight and budget row 111 s (4.2x too high)
- `scripts/tests/integration-train-c-selftest.sh`: CI 143.2 s, weight 36 s (4.0x too low)
- `scripts/tests/evidence-record-selftest.sh`: CI 32.1 s, weight 8 s (4.0x too low)
- `prod-new/modules/broker-nats/.../nats-selftest.sh`: CI 18.3 s, weight 5 s (3.7x too low)
- `scripts/tests/pin-drift-selftest.sh`: CI 10.0 s, weight 3 s (3.3x too low)
Also notable: cache-redis 102 -> 40.8, monorepo-assembly 103 -> 41.3, db-mongo 110 -> 62.6 (budget rows too high, now debt
that is no longer owed), while assembled-unit-cassandra-verify (CI 222 s vs row 133), gate-cache-wiring (121 vs 45), and
install-hosts-smoke (124 vs 40) exceed the 60 s default by far and are NOT visible as exceptions at their true size.
Not done here: no row was changed.

## Not proven
- The weights table also drives LPT shard packing, where relative weight matters more than the absolute second; a CI-derived
  table could change the shard plan (not tested).
- Only 5 runs, one runner class, all pushes of one afternoon; cache-hit runs of a suite do not appear in `results.tsv` (they
  live in `cache-hits.tsv`) so a cached suite can be MISSING in a future window.

## Hypothesis (falsifiable)
Regenerating every row of `selftest-weights.tsv` and the exception rows of `time-budget.tsv` from the median of the last 5 master
CI runs' per-suite `duration_ms` (same runner class) will leave at most 5% of rows beyond 1.5x / 5 s of the CI median on the next
5 master runs (today: 45 of 158 = 28%), and will not lengthen the slowest selftest shard by more than 10% (LPT with true weights).
Falsified if, after a regeneration, more than 5% of rows are STALE again within 5 runs, or the slowest shard grows by more than 10%.

## Applied
`python3 -I -B scripts/ci-durations.py --write` (new mode; selftest 20 ok) was run live over the last 5 successful master pushes (159 names). Weight rows: 48 rewritten (stale rows -> CI median; accurate rows untouched; no suite without CI data dropped). time-budget.tsv: 30 exception rows deleted (CI median < 60 s, a gate: under its 15 s default), the rest set to the median rounded up, 15 rows added ("over R37 budget: debt"). `time-budget-check.py --weights`: 0 failures. After the rewrite ci-durations reports 1 name off: the new ci-durations selftest suite, with no CI data yet (a row is never dropped for that).

Shard plan (`evidence-record.sh --shard-plan 8`, CI EVIDENCE_SHARDS=8), sum of weights of the heaviest shard: old weights/old plan 611 s; old plan under the true weights 999 s; new weights/new plan 700 s (N=10: 560 s, N=12: 467 s, N=40: 222 s). So the slowest shard grew 15% in table terms versus the stale table (H-CI bound is 10%), but the stale table was understating it: real heaviest-shard weight under true weights is 700 s, not 611 s. The weights are serial suite seconds; the CI job < 2 min rule is NOT met by this arithmetic at N=8 (suites inside a job run in parallel, so the weight sum overstates wall time, but no shard-wall measurement was made here). Reported, not hidden.

Honest debt list: suites with CI median over 60 s (39 rows now in time-budget.tsv), top:
- `scripts/tests/assembled-unit-cassandra-verify-selftest.sh`: 223 s
- `scripts/tests/assembled-unit-oracle-verify-selftest.sh`: 178 s
- `scripts/tests/assembled-unit-mysql-verify-selftest.sh`: 153 s
- `scripts/tests/integration-train-c-selftest.sh`: 144 s
- `scripts/tests/assembled-unit-opensearch-verify-selftest.sh`: 144 s
- `scripts/tests/assembled-unit-sqlite-verify-selftest.sh`: 137 s
- `prod-new/modules/service-scala/scripts/tests/service-scala-selftest.sh`: 127 s
- `scripts/tests/install-hosts-smoke-selftest.sh`: 125 s
- `prod-new/modules/service-kotlin/scripts/tests/service-kotlin-selftest.sh`: 125 s
- `prod-new/modules/db-sqlite/scripts/tests/sqlite-selftest.sh`: 123 s
- `scripts/tests/gate-cache-wiring-selftest.sh`: 122 s
- `prod-new/modules/service-node/scripts/tests/service-node-selftest.sh`: 116 s

How H-CI is judged: after the next 5 successful master pushes, rerun `python3 -I -B scripts/ci-durations.py` read-only (default 5 runs); H-CI holds if STALE+MISSING <= 5% of names (about 8 of 159) and the slowest shard (plan above, rerun on the then-current weights) grew <= 10%. The 15% above is measured against the stale table; judge the next window against 700 s.
