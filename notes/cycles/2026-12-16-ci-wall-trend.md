# CI wall trend of master pr.yaml, 2026-12-09 .. 2026-12-15

Measured by `scripts/ci-wall-trend.py` (`make ci-wall-trend DAYS=7`), rows in `benchmarks/ci-wall-trend.tsv` (one UTC day per row,
append-only, a day already present is never rewritten, today is never written). Source: `gh run list --workflow pr.yaml --branch master`
plus the jobs API of each run (536 runs, 143 failed-job logs read). Facts only; no cause is claimed for a change in a number.

## Table (seconds; p90 is nearest-rank)

| day | runs | green | green % | reruns | red transient | red other | cancelled | wall med | wall p90 | max shard med | max shard p90 | queue med |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 12-09 | 60 | 43 | 71.7 | 0 | 0 | 4 | 13 | 536 | 815 | 376 | 435 | 2 |
| 12-10 | no master pr.yaml run created that day | | | | | | | | | | | |
| 12-11 | 90 | 27 | 30.0 | 0 | 1 | 21 | 41 | 442 | 778 | 331 | 414 | 2 |
| 12-12 | 141 | 37 | 26.2 | 0 | 0 | 60 | 44 | 477 | 794 | 246 | 305 | 110 |
| 12-13 | 14 | 11 | 78.6 | 0 | 0 | 1 | 2 | 422 | 592 | 174 | 192 | 183 |
| 12-14 | 134 | 69 | 51.5 | 2 | 0 | 50 | 15 | 372 | 634 | 155 | 186 | 150 |
| 12-15 | 62 | 48 | 77.4 | 1 | 0 | 12 | 2 | 372 | 581 | 146 | 180 | 80 |

Max shard = per run the longest `selftests (shard N)` job, then the median / p90 over the day's runs. Queue = median over every job of
started_at - created_at. Wall = updatedAt - createdAt of the run (a re-run attempt extends it). Cancelled runs are superseded pushes.

## What changed when (UTC, commit dates)

- 12-11 09:58 `22680c7f` the shard plan weighs predicted cache hits near zero on pull requests.
- 12-12 12:40 `794fc59f` selftests 8 -> 24 shards, weights re-measured from the last 3 green runs. 13:30 `538c51a8` suite-inputs shards follow a measured plan. 19:11 `8d913d83` re-weigh from the median of three green runs.
- 12-14 01:47 `289893f4` re-weigh of 181 suites, 24 -> 32 shards. 12:41 `3f9d7fab` re-weigh of 82 suites, kotlin in three parts. 14:03 `9d291cb9` stays at 32 shards (50 unmeasured against the hosted-runner concurrency cap).
- 12-14 splits under the 60 s ceiling: `af520ab9` sqlite a/b/c, `7196c5d8` kotlin, `311d3c1d` cpp, `90eb925d` mongo, `dbb337f6` elixir, `3d497863` shard selftest, `5367414c` java; 12-15 `8b0378db` scala in three parts.
- 12-14 17:36 `5cfa3474` one shard wall-time model fitted to CI; 21:47 `e72d6472` re-weigh 2 and refit. 12-15 18:25 `75b354e0` re-weigh 3 and refit.
- 12-14 17:58 `b9d19f80` and 18:26 `8f3dfc2d` the non-chain jobs queue behind `fast` so the selftest shards start first. 19:47 `6f35281e` Go toolchain restored from cache (master-only save).
- 12-15 pools and poll fixes: `51ff0a07` forward-clock-suites pool, `8cc52367` gate-cache-wiring pool of 4, `ae9c32e1` / `9020bff8` poll-no-liveness rule and fixes, `9105fb3a`, `9547e1f3`.
- 12-16 `3d4284ce` monorepo-root-ci selftest in two parts, `fd21796e` re-weigh 4 (not in the table: today is a partial day).

## Readings

- Max shard median 376 -> 146 s and p90 435 -> 180 s from 12-09 to 12-15; run wall median 536 -> 372 s, p90 815 -> 581 s.
- Queue wait median was 2 s on 12-09 and 12-11, then 110, 183, 150 and 80 s on 12-12 .. 12-15, the days with 24 and 32 shards.
- Green % was 30.0 and 26.2 on 12-11 and 12-12 with 41 and 44 cancelled runs; 77.4 on 12-15. Reruns (attempt > 1): 3 in the window.
- One red in the window is classified transient (12-11). The classifier is conservative: a signature must sit in the error window of every failed job's log. A red with no match counts as red other, so the transient count is a floor.

## Shard count vs the hosted-runner cap (p281, 2026-12-16)

Measured on the last 12 green master pr.yaml runs (jobs API created/started/completed of every job; 67-126 jobs per run):

- Max concurrent running jobs of one run: 20 in all 12 runs, the free-tier hosted-runner cap. Median queue of a selftests shard 2-20 s, max 98-124 s: the later shards wait for a slot.
- Critical path: the 32 shards finish at 216-303 s (median 232) after creation; the run ends 35-211 s later (median 90 s) on whatever still holds slots: `gates` (waits for everything), `image-scan-proof`/`image-scan-planted`/`scaffold`, the 8 suite-inputs shards and 14 eval jobs, all started only after `fast` and queued behind the shards. Wall 285-444 s, median 330 s.
- The wall is therefore slot-seconds / 20, not max shard: 32 shards of ~88 s are ~2800 slot-seconds of which ~1150 are per-shard fixed overhead (c = 36.5 s each).

Model: wall(N) = list schedule on 20 slots (FIFO by creation, `needs` as in pr.yaml) of the shard plan `evidence-record.sh --shard-plan N` priced by `shard-model.py` (a=0.0814, b=0.6719, c=36.5, noise sigma 22 s) plus the other jobs' durations sampled from the 12 runs; 1500 draws each. Calibration at N=32: predicted median 309 s, p90 339 s vs measured median 330 s (the model has no other runs competing for slots; the "bg 4" row removes 4 slots).

| N | max shard (pred) | wall med / p90, no other runs | wall med / p90, 4 slots taken |
|---|---|---|---|
| 12 | 118 s | 252 / 272 | 275 / 296 |
| 16 | 108 s | 250 / 270 | 293 / 336 |
| 20 | 107 s | 266 / 297 | 314 / 359 |
| 24 | 107 s | 283 / 322 | 334 / 367 |
| 32 | 107 s | 309 / 339 | 365 / 394 |

Decision: `EVIDENCE_SHARDS` 32 -> 16 (predicted p90 -20% with no competing runs, -15% with 4 slots taken; N=12 is no better and its largest shard is over the 110 s budget). Everything that reads it follows pr.yaml: the matrix, both env entries, `make shard-plan-check` (largest predicted 108 s at 16). The suite-inputs shards (8) are a separate plan and unchanged.
Prediction to check: run wall median about 270 s (from 330), p90 about 340 s (from ~440), queue median under 10 s.
