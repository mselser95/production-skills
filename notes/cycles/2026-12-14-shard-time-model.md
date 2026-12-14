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
