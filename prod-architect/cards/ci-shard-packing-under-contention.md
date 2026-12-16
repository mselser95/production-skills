---
id: ci-shard-packing-under-contention
cite: paper:tetris-multi-resource-packing
evidence: moderate
thresholds: derived
decision: how to assign test suites to parallel CI runners when suites running together slow each other down, so that a wall-time sum is not the right input
tools: none
alternatives: none
related: ci-colocation-interference-profiling, ci-shard-sizing-when-runners-differ-in-speed, ci-shard-count-queue-and-makespan-floor
---
## When
Preconditions: Suites are packed onto a fixed number of runners by a model of their wall seconds, you can record user and system CPU seconds per suite beside the wall, and the observed shard wall exceeds the model's prediction for some shards. [own: the packer needs a measured input, so first check whether CPU time is recorded]
Scale: In this repository the shard maximum was 132 to 156 s, and the shard model's p90 error went from 15.5 to 29.3 s over 736 samples at the 75b354e0 reweigh. [own: figures from the 75b354e0 commit message and the dispatching job's note, measured on master CI runs]
## Choose
- Treat a suite as a demand vector over CPU, memory, disk and network and place it where it fits the free capacity of a runner on every dimension, and not on wall seconds alone. [cite: paper:tetris-multi-resource-packing]
- Place the long and hard-to-pack suites first and fit the short ones around them. [cite: paper:graphene-packing-dependency-aware-scheduling]
- Read the makespan floor before tuning: no packing beats the larger of total work divided by runners and the longest single suite, and longest-first list scheduling stays within 4/3 minus 1/(3m) of the best for m runners. [cite: paper:graham-multiprocessing-timing-anomalies]
- Record the per-suite CPU and compute cpu over wall before changing the packer; the repository writes the sidecar in c4d718d0 and prints the ratio with scripts/cpu-ratio.py. [own: the ratio decides between a CPU-sum constraint and a wait term, and it is measured on this repository]
- Do not carry the identical-runner longest-first guarantee over to runners of unequal speed: longest-first has its own, separate analysis for processors of different speeds, read here from its abstract only. [cite: paper:lpt-schedules-uniform-processors]
- When the speed of a runner cannot be predicted, an idle runner may take work from a busy one at runtime; work stealing has a proven expected-time bound for dependent threads on identical processors, read here from its abstract only. [cite: paper:work-stealing-multithreaded-scheduling]
- Predict a suite's slowdown next to its neighbours from a short profile and keep the predicted slowdown under a bound, instead of trusting a solo wall. [cite: paper:quasar-resource-efficient-cluster-management]
- Where one suite forks many processes, measure its pressure on and sensitivity to the shared cores with a probe and predict the co-run from the two numbers. [cite: paper:bubble-up-sensible-colocations]
- Do not read CPU share as the only guide to a latency-critical job's slowdown; a feedback check on the real wall of the shard is the safer signal. [cite: paper:heracles-resource-efficiency-at-scale]
- Expect parallel runs to share state and interfere, so measure a shard's wall under the packing in use and not by summing solo walls. [cite: paper:test-suite-parallelization-open-source]
- Add a sum-of-CPU limit per runner only if cpu over wall is near 1 for the outliers; if the ratio is far below 1, the suite waits and CPU packing cannot help. [own: a ratio near 1 means CPU contention explains the inflation, per the 2026-12-15 note]
## Avoid
- Fitting a wall-seconds sum as if suites were independent, since co-run suites compete for cores and the sum underpredicts the busy shard. [cite: paper:test-suite-parallelization-open-source]
- Packing on a single dimension when the suites differ in what they stress, which over-allocates the other dimensions. [cite: paper:tetris-multi-resource-packing]
## Trade-offs
A multi-dimension packer needs per-suite profiles and refits; a wall model is cheap and wrong under contention. Waiting time is not addressed by any packing and needs its own fix.

Reversal trigger: When the model's p90 holdout error stays above 30 s after adding CPU as an input, drop the extra term and keep the wall model. [own: 30 s is assumed from the 29.3 s p90 measured at 75b354e0, so a gain must beat it]
## Failure modes
- The CPU sidecar is missing for a suite, so the packer falls back silently. Detect with a count of suites without a cpu row per run.
- One shard exceeds the predicted wall by a wide margin. Detect with the per-shard predicted against actual wall in the CI summary.
- A runner is overcommitted by the CPU limit and every shard slows. Detect with the sum of cpu over wall per runner above its core count.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no shard packer. [tools: monorepo-root]
- A contention-aware packer: none in tree.
