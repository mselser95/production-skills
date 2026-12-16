---
id: ci-shard-sizing-when-runners-differ-in-speed
cite: paper:paragon-qos-aware-scheduling
evidence: anecdotal
thresholds: derived
decision: when the runners of one CI run differ in speed, whether to plan the shards for the slow runner, to measure each runner's speed in the run and feed it to the packer, or to rebalance at runtime by work stealing
tools: none
alternatives: none
related: ci-shard-packing-under-contention
---
## When
Preconditions: One CI run spreads suites over a fixed number of shards on the same runner image, each shard job can record its CPU model and a fixed calibration time, and the packing is decided before the shards start. [own: the calibration is the runner fingerprint sidecar written per shard since commit 1a74f3fb]
Scale: In this repository one run of 32 shards on one image landed on 6 CPU models with a fixed sha256 1 GiB calibration of 634 to 1035 ms, a ratio of 1.63, and the CPU model explained most of the spread. [own: ONE run, 49713456867, 32 shards, f218df34 and the first 32 rows of benchmarks/runner-shards.tsv]
Scale: The dataset at fdce86dc holds 160 rows from 5 runs with a calibration of 621 to 1115 ms over 7 CPU models, and the CPU model alone accounts for 0.82 of the calibration variance; the per-run max-to-min ratio is 1.59 to 1.72. [own: computed from benchmarks/runner-shards.tsv, 160 rows, 5 runs, an eta-squared of the calibration on the CPU model]
Scale: The wall-only shard model had a p90 error of 29.3 s over 736 samples at 75b354e0 and underpredicted the busiest shard by 25 to 30 s; a CPU-sum term did not help on a 2-run holdout of 8 runs, 6f4ad0ad. [own: the 2026-12-14 shard-time-model note, 8 runs, 256 shard samples, a falsified model]
## Choose
- Plan for the slow runner when the spread is small next to the budget: scale every predicted wall by the slowest calibration seen, and accept that the fast runners idle. That gives the guaranteed makespan and no new moving part. [own: assuming the slowest runner is the draw that sets the run's wall, a plan sized for it is the worst case by construction]
- Measure the speed per run only when the packer can use it: calibrate on each shard, and a later run can pack with a speed per shard class, because machines of unequal speed need a placement that knows the speed. [cite: paper:paragon-qos-aware-scheduling]
- Do not assume the runner you get is the one you profiled: a profile taken on one machine class predicts a co-run on another only when the classes are modelled, so the CPU model is a covariate to test and not a constant. [cite: paper:quasar-resource-efficient-cluster-management]
- Keep the longest-first list rule for the plan, and read its guarantee as a statement about identical machines: the bound of 4/3 minus 1/(3m) does not carry over when the machines differ in speed, so a plan that ignores speed can exceed it. [cite: paper:graham-multiprocessing-timing-anomalies]
- The longest-first rule has its own analysis for machines of unequal speed, a separate result from the identical-machine bound; this card does not quote its figure, because only the abstract was read and it states no number. [cite: paper:lpt-schedules-uniform-processors] [own: from abstract, the paper studies LPT schedules on processors of different speeds and independent tasks; the bound is left without a number on purpose]
- Rebalance at runtime when speed cannot be predicted: let an idle shard pull the next suite from a shared queue or steal from a busy one, so a slow runner simply takes fewer suites. [cite: paper:work-stealing-multithreaded-scheduling] [own: from abstract, the paper proves a bound for work stealing on identical processors with dependent threads; that a slow runner takes fewer suites is the mechanism, not a measured result of the paper]
- Close the loop with a feedback check on the real wall of the shard and not a model of the runner, since a predicted share of resource is a poor guide to a latency-bound job's slowdown. [cite: paper:heracles-resource-efficiency-at-scale]
- Place the long and hard-to-pack suites first, then fit short ones around them, whichever of the three options is chosen. [cite: paper:graphene-packing-dependency-aware-scheduling]
## Avoid
- Refitting the shard model with calib_ms as a covariate on fewer than 30 runs: 5 runs are in the dataset, 8 was enough to falsify the CPU term and not enough to separate runner speed from neighbour interference. [own: the 2026-12-14 note says reopen only with 30 runs or more and a per-shard speed covariate]
- Packing on one resource dimension when the suites stress different ones, and reading a calibration of the CPU alone as the whole speed of a runner. [cite: paper:tetris-multi-resource-packing]
## Trade-offs
Planning for the slow runner is cheap, predictable and wasteful, and it needs no new data. A per-run speed measure needs the covariate to pay for itself, and costs a calibration of about one second per shard. Runtime rebalancing removes the need to predict speed but moves the plan out of the artifact: the shard sets are no longer fixed, per-shard results are harder to compare run to run, and a suite that is cut in the middle cannot move.

Reversal trigger: If a refit over at least 30 runs with calib_ms as a covariate cuts err_max below 25 s on a held-out run, model the speed and pack with it; otherwise rebalance at runtime. [own: assuming 25 s, since the busiest shard was underpredicted by 25 to 30 s at 75b354e0, so a gain must beat that]
Reversal trigger: If the max-to-min calibration ratio of a run falls below 1.2 for 10 consecutive runs, the runners are effectively uniform and the plain longest-first plan stands. [own: assuming 1.2, a spread under 20 percent is inside the 10 s per-run noise of a 100 s shard]
## Failure modes
- The calibration is missing or constant on a shard, so a speed covariate is silently zero. Detect with the count of shard rows with an empty calib_ms in benchmarks/runner-shards.tsv.
- A speed covariate fits the 5 runs and fails on the next one. Detect with the held-out err_max per refit on the run that the fit never saw.
- Work stealing hands one long suite to the slowest runner last and the tail grows. Detect with the per-shard finish time against the median finish in the CI summary.
## Alternatives
- `monorepo-root` holds the repository layout and ships no shard packer, no runner calibration and no work queue. [tools: monorepo-root]
- A speed-aware packer and a runtime work queue for CI shards: none in tree.
