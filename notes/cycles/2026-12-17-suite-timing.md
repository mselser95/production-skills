# Per-suite selftest timing and the weights refresh (2026-12-17)

provenance: candidate (ttl 2027-06-30) -- pinning: false. Measurement note; the checks it adds are `scripts/selftest-weights-refresh.py` and the
pool's timed line, both proven by `scripts/tests/selftest-weights-refresh-selftest.sh`.

## Before (scout, last 3 green master runs)

- 5 selftest shards ran 125-157 s, over the 2-minute rule: shards 20, 14, 22, 4 and 28.
- `benchmarks/selftest-weights.tsv` has many stale rows (broker-cache: row 203, about 28 s measured) and some suites have no row because they
  were split or renamed (service-java-b, about 116 s, among them).
- The shard plan packs by those weights, so the packing is wrong, and nobody could fix them: the pooled runner (`run_suites_pool`) printed
  `<suite> ok` only, with no seconds and no cache-hit marker.

## What changed

- With `SELFTEST_TIMES` set, or in CI mode (`GATE_CACHE_CI=1` with `GATE_CACHE` readonly/verify: the workflow's own env, so no workflow edit), the pool
  prints `<suite> ok <secs>s cold`, `<suite> cached <secs>s cached` and `<suite> FAIL <secs>s cold`: the seconds are the suite's own wall inside the
  pool. The line prefix is kept, so every grep of `<suite> ok` still matches. With neither, the line is byte-identical to the sequential one
  (the pool/sequential byte-identity cases of `selftest-pool-selftest.sh` stay as they were).
- `scripts/selftest-weights-refresh.py LOG...` prints a proposed TSV (median COLD seconds per suite; cached and FAIL lines are no sample) and a
  diff: stale rows (> 30 %), missing rows, orphan rows. It never writes the registry. `--check` exits 1 for a suite with no row or a heaviest
  shard (plain LPT over 32 shards) predicted over 120 s.

## After

Not measured here: no cold measurement can be taken on a loaded shared host. The next step is one master run's shard logs
(`gh run view <id> --log > f`) through the script, then a reviewed edit of the weights rows.
