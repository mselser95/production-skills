# T-wire-ci: rows to register (from measured runs, 2026-12-05/06)

Weights are seconds at --cpus 1 with a WARM content-keyed GOCACHE (timing pass 2, round 1, VM load ~3;
single run, to be replaced by medians of 3 when Docker is back). Counts are ok(+skipped) per part file,
for the per-FILE rows of benchmarks/mutation-baseline.md. The baseline total must equal the sum of rows.

| file | count | weight s |
|---|---|---|
| scripts/tests/lint-parallel-selftest.sh | 25 | 27 (over) |
| scripts/tests/lint-parallel-b-selftest.sh | 9 | ? |
| scripts/tests/lint-parallel-c-selftest.sh | 5 | 13 |
| scripts/tests/lint-parallel-d-selftest.sh | 10+1 | 14 |
| prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh | 375+1 | 8 |
| …-b / -c / -d / -e / -f | 21+1 / 54 / 13 / 31 / 71 | ? / ? / ? / 29 (over) / 6 |
| scripts/tests/monorepo-root-rules-selftest.sh, -b, -c, -d | 63 / 112+1 / 70 / 42 | 8 / 12 / 9 / 23 (over) |
| scripts/tests/monorepo-root-matrix-selftest.sh, -b … -g | 155 / 7 / 7 / 3 / 18 / 8 / 16 | 7 / 13 / 12 / 11 / 10 / 13 / 13 |
| scripts/tests/monorepo-root-tail-selftest.sh, -b | 96+1 / 126 | 10 / 21 (over) |
| scripts/tests/monorepo-root-ci-selftest.sh, -b … -h | 24 / 32 / 33 / 95 / 128 / 15 / 12 / 11 | 5 / 2 / 9 / 12 / 13 / 17 / 29 / 25 (f-h over) |
| scripts/tests/ds-ui-selftest.sh, -b, -c | 232+1 / 25 / 13 | ? / 7 / ? |
| _shared/probes/shard-selftest.sh, -b, -c, -d | 18 / 15 / 7 / 9 | 3 / 3 / 3 / 2 |
| scripts/tests/ds-gallery-selftest.sh, -b … -e | 148 / 60 / 5 / 1 / 8+1 | ? / 7 / 15 / 13 / 14 |
| scripts/tests/install-hosts-selftest.sh, -b, -c, -d | 7 / 24 / 8 / 17 | ? / 13 / ? / 12 |
| scripts/tests/install-hosts-mutations-selftest.sh, -b, -c | 26 / 12 / 9 | 9 / 7 / 7 |
| scripts/tests/install-hosts-smoke-selftest.sh (not split) | 25 | 10 (was 19) |
| scripts/tests/integration-train-a … -g-selftest.sh | 40 / 88 / 534+2 / 6 / 8 / 10 / 6 | 13 / 30 (over) / 15.5 (over) / 14.5 / 13 / ? / ? |
| _shared/probes/acceptance-audit-selftest.sh, -b, -c, -d (+ template mirrors) | 24 / 46 / 78 / 3 | 2 / 9 / 4 / 8 |
| _shared/probes/verify-standard-startup-selftest.sh (new) | 10 | 6 |

'?' = not in the slow list, so not re-timed warm; take it from the median-of-3 pass.
Also: Makefile EVAL_PARTS; strace + actions/setup-python in CI; selftest-budget --ci wiring; cache keys
include the image digest; GOCACHE content-keyed (actions/cache on go.sum + go version + image digest).
Still over 15 s (next tasks, one agent each): integration-train b/c, db-observability e, monorepo-root-ci
f/g/h (29 template copies per mutant), lint-parallel a, monorepo-root rules-d and tail-b.
