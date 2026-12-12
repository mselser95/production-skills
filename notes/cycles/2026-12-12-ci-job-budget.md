# 2026-12-12 CI job budget: selftest re-weigh after the day's speedups

Source: `results.tsv` of every shard artifact of the three green master `pr.yaml` runs 21375bdd, bd565a15 and 4a29474f
(72 artifacts, `duration_ms` of each `selftest:<suite>` line); weight = median of the three, rounded up by
`scripts/selftest-weights.sh --merge`. Three suites without a measured line kept their row.

## Before / after
- Sum of weights 4304 s -> 3597 s; 120 of 171 rows changed.
- Shard plan (24 shards, `evidence-record.sh --shard-plan 24`): max shard weight 150 s, min 149 s (balanced);
  `scripts/tests/evidence-shard-selftest.sh` 114 ok, 0 failed.
- time-budget.tsv: exceptions lowered to the measured value, 9 stale ones deleted (sqlserver, clickhouse, acceptance-audit,
  db-observability, service-elixir, ds-gallery, install-hosts, integration-train-a, monorepo-root-rules), 4 added (single-suite-run-a 71,
  dynamodb 61, integration-train-b 76, select-example 67). The unverified oracle estimate (45) is now measured: 15 s.

## Top changes (seconds)
- bash-portability-selftest.sh 142 -> 61
- sqlserver-selftest.sh 85 -> 18
- monorepo-root-ci-selftest.sh 128 -> 65
- integration-train-a-selftest.sh 120 -> 58
- clickhouse-selftest.sh 84 -> 28
- service-elixir-selftest.sh 93 -> 46
- db-observability-selftest.sh 96 -> 51
- service-node-selftest.sh 114 -> 72
- cassandra-selftest.sh 60 -> 23
- service-java-selftest.sh 128 -> 93
- mysql-selftest.sh 97 -> 65
- install-hosts-selftest.sh 83 -> 52
- eval-power-selftest.sh 2 -> 32
- oracle-selftest.sh 45 -> 15

Mutation: deleting the select-example exception row makes time-budget-check FAIL (1 failure); restored, 0 failures.
