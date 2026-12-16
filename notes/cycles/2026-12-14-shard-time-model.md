# Shard wall-time model, 2026-12-14 (p186)

Two predictions of one selftests shard's wall disagreed ("weight sum / 32 = 139 s, over 110" vs "max(longest suite, sum/2) + 29 s = 93-98 s"). Both were
guesses. The data (10 green master push runs, 320 shard jobs: job wall from `gh api .../jobs`, per-suite seconds from the `shard-<i>` artifacts) says:

    shard_wall = 0.114 * sum(weights) + 0.813 * max(weight) + 25.5      (seconds, job wall, queue wait excluded)

- A shard runs its suites in a pool of 4 (`ubuntu-latest`, `SELFTEST_JOBS` default min(4, CPUs)), so the sum is mostly hidden behind the tail:
  the longest suite sets the wall, the rest runs beside it. The sum term is weak: leave-one-run-out error is the same without it
  (mean 10.5 s / p90 23.0 s for `M + c`, vs 10.6 / 23.9 for `S, M, c`), and a refit on fewer runs pushes `a` to 0 or below, so `a` is floored at 0.02
  (a packer needs it as a tie-break). The first prediction (sum / 32, i.e. sum-dominated) is wrong; the second is close in form but its `c = 29` is
  about right and its `max(M, S/2)` over-credits the sum.
- c = 25-34 s is the job's fixed cost (checkout, six tool installs, cache restore, upload).
- Error of the fit: |residual| mean 9.5 s, p90 20.6 s, max 54.8 s (shard jobs; the spread is runner speed, which moves a whole run by +-10 s).
- Held out (fit on the first 9 runs, predict the newest, never seen): predicted max 122 s / p90 107 s vs measured 133 / 118 (an unusually slow run,
  per-shard mean error 18.5 s); fit on the first 7, predict the newest 3: predicted max 126 / p90 111 vs measured 133 / 112.
- Measured over the 10 runs (current plan): shard max 133 s on average (112-150), p90 114 s (104-122), median 90 s.

Planner: `evidence-record.sh --shard-plan N` packs by the model when `benchmarks/shard-model.tsv` exists (each suite to the bin with the lowest
`a*(load+w) + b*max(bin max, w)`), else the plain LPT, byte for byte. At 32 shards: plain LPT predicts max 121.9 / p90 116.2; model-aware 117.2 / 110.7.
Four shards are a single suite of 92-99 s each (`opensearch`, `service-java-a`, `service-java-b`, `bash-portability`): predicted 111-120 s, over 110 whatever the
packing; `shard-model.py check` prints them as DEBT (each has a `benchmarks/time-budget.tsv` row) and fails on any other shard over the budget.
Lowering those four needs the suites split (the weight, not the packing, is the lever: each second off the longest suite is 0.8 s off its shard).

Not proven: the model-aware plan's measured walls (it lands with this change; CI will say). The sample is one runner class on one day.
Refit: `make shard-model-fit RUNS=10 ARGS="--write --holdout"`; check a plan: `make shard-plan-check N=32`.

## 2026-12-15: CPU term (cpu.tsv sidecar, c4d718d0 + 1d8b3b03) -- FALSIFIED, no planner change

Hypothesis: shard wall is CPU-bound, so `a*sum(cpu) + b*max(wall) + c` (or a roofline `max(max wall, sum(cpu)/4/eta) + c`, or both sums)
predicts a shard better than `a*sum(wall) + b*max(wall) + c`. Data: the 8 green master push runs after 1d8b3b03 (49671971353 ..
49678830160, 32 shards each, 256 shard samples; every shard artifact carried cpu.tsv; the 1d8b3b03 run itself had none). 1102 suite
samples over 5 s: cpu/wall median 0.83, p90 1.95, max 3.14 (cpu_ms = user+sys of the suite's reaped children).
Held-out (fit on the 6 older runs, score on the 2 newest; weights = training medians), abs error of the job wall:

| model | holdout p90 | holdout max | predicted max / measured max | predicted p90 / measured p90 |
|---|---|---|---|---|
| old: sum(wall), max(wall), c | 19.3 s | 49.7 s | 145 / 172 | 117 / 120 |
| new: sum(cpu), max(wall), c | 26.4 s | 46.9 s | 148 / 172 | 121 / 120 |
| both sums | 21.2 s | 58.7 s | 142 / 172 | 115 / 120 |
| roofline max(max wall, sum(cpu)/4)*s + c | 24.6 s | 54.0 s | 142 / 172 | 115 / 120 |

Leave-one-run-out over all 8 runs (mean per-run p90 / mean per-run max): old 22.2 / 44.0, cpu 24.5 / 44.4, both 21.9 / 45.6, roofline 23.6 / 46.1.
Verdict: the CPU term does not lower err_p90 (worse on the holdout and leave-one-out) and err_max moves by 3 s on one split and the wrong way on
the other. The 25-50 s residual, and the 25-30 s underprediction of the shard max, are not carried by a per-shard CPU sum: the unexplained part
is per-run/per-shard (runner speed, neighbour suites' interference inside one pool) and a 8-run sample cannot separate it. The acceptance bar
(lower err_p90 AND lower err_max) fails, so no benchmarks/selftest-cpu.tsv, no packer admission test, no model change. Reopen only with more
runs (>= 30) AND a per-shard runner-speed covariate; fit with `shard-model.py fetch` extended to also keep cpu.tsv (artifact entry `cpu.tsv`).

## 2026-12-16: runner dataset at 59 runs (p309) -- the >= 30-run precondition for a calib_ms refit is met

`benchmarks/runner-shards.tsv` (`scripts/runner-dataset.py`, `make runner-dataset`) now carries every concluded master `PR` run whose shard
artifacts were still there: 59 runs, 1725 (run, shard) rows, against the 30 the refit needs (it had 10 runs / 320 rows). New columns `conclusion`
(success or failure: no cancelled run had a shard with artifacts) and `evidence_shards` (the run's matrix size; the 10 old rows backfilled as success / 32).
Split: 32-shard regime 49 runs (31 success, 18 failure; 46 with all 32 shards, 1565 rows); 16-shard regime 10 runs (7 success, 3 failure; all
complete, 160 rows). Runs older than the runner.tsv fingerprint (before 49677325753) have no covariate and are not rows.
Analysis (computed inline from the file, no script kept): CPU model explains 0.39 of the calib_ms variance over all rows, but that is one shard (run 49822186975 shard 24, a failure) at
5019 ms (7x the median); without it (1 row over 2000 ms) 0.74 overall, 0.74 at 32 shards, 0.77 at 16 (7 CPU models,
calib 617 to 1142 ms). Per-run max/min calib: median 1.67 (32 shards 1.69, 16 shards 1.59), range 1.46 to 2.21 trimmed (7.98 with the outlier), none under 1.2,
so the "runners are uniform" reversal trigger of the card is not near. corr(calib_ms, job_wall_s) = 0.26 over all rows. Not done here: the refit itself
(shard-model.py is another change's); this only lifts the data bar from 10 to 59 runs.
