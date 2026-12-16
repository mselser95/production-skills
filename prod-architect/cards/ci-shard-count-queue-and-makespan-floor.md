---
id: ci-shard-count-queue-and-makespan-floor
cite: paper:graham-multiprocessing-timing-anomalies
evidence: moderate
thresholds: derived
decision: how the wall of a run is predicted when shards compete for a bounded number of hosted runners, so that fewer shards are not assumed to free capacity
tools: none
alternatives: none
related: ci-model-fitted-range-gate, ci-shard-packing-under-contention, ci-model-canary-before-change, ci-model-refit-window-and-variance
---
## When
Preconditions: a run is split into N shards, at most a fixed number of jobs run at once (20 on the hosted free tier), and the run also holds other jobs that wait for the same slots. [own: the cap of 20 is the measured maximum in the 2026-12-16 note]
Scale: the cap was 20 concurrent jobs in all 12 runs read, the median queue of a selftests shard was 2 to 20 s with a maximum of 98 to 124 s, and at 16 shards the queue median was 84 to 139 s per run, no lower than at 32. [own: figures from `notes/cycles/2026-12-16-ci-wall-trend.md`, measured on master CI runs]
## Choose
- Predict the run wall as the larger of total work over the slots a run really gets and the longest single shard, because list scheduling cannot beat that floor and stays within a known factor of the best order. [cite: paper:graham-multiprocessing-timing-anomalies]
- Count the slots the run really gets, which is the cap minus the jobs of the same run that are not selftests shards, and not the cap itself. [own: the other 100+ jobs queue behind the same 20 slots whatever N is, per the 2026-12-16 note]
- Measure the shard wall under the packing in use, since suites that share a runner interfere and a sum of solo walls understates it. [cite: paper:test-suite-parallelization-open-source]
- Read the slowest shard, not the mean, as the run's signal: the run waits for its slowest part, and a wider fan-out raises the chance of one slow part. [cite: paper:tail-scale]
- Keep the host mix in the baseline: hosted runners of the same label differ in speed from run to run, so compare against a window of runs, never against one. [cite: paper:iaas-performance-variation-predictability]
## Avoid
- A model that has no queue term and assumes slots freed by fewer shards go unused. [own: that assumption is the one the 2026-12-16 note names as wrong]
- Applying the identical-machine order guarantee to runners of unequal speed. [cite: paper:graham-multiprocessing-timing-anomalies]
## Trade-offs
Adding a queue term needs the queue time of every job in a run, which the CI summary does not yet print per run; without it the term is a fitted constant and is exact only in the fitted range.

Reversal trigger: When the queue median of a run is under 10 s in 10 consecutive runs, drop the queue term and keep the floor. [own: 10 s and 10 runs are assumed bounds]
## Failure modes
- The queue term is fitted on a quiet week and the cap binds on a busy one. Detect by the per-run queue time against the term's prediction.
- The floor is read as the prediction. Detect by comparing the measured wall with the floor in the cycle note.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no queue model. [tools: monorepo-root]
- A queue term in `scripts/shard-model.py`: none in tree.
