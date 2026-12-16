---
id: ci-model-fitted-range-gate
cite: paper:automated-empirical-performance-modeling
evidence: moderate
thresholds: derived
decision: whether a fitted wall-time model may decide a change to the shard count, or only describe the regime it was fitted on
tools: none
alternatives: none
related: ci-model-canary-before-change, ci-shard-count-queue-and-makespan-floor, ci-model-refit-window-and-variance
---
## When
Preconditions: a wall-time model (here the shard model in `scripts/shard-model.py`, coefficients in `benchmarks/shard-model.tsv`) is fitted on CI runs at one configuration and is asked to rank another configuration, such as a different `EVIDENCE_SHARDS` in `.github/workflows/pr.yaml`.
Scale: the model was fitted at 32 shards where per-shard weight sums were 100 to 190 s, was asked about 16 shards where the sums are 110 to 374 s, predicted a 108 s largest shard, and the median of the 7 measured runs was 242 s. [own: figures from `notes/cycles/2026-12-16-ci-wall-trend.md`, section "Measured: 16 shards were worse than 32"]
## Choose
- Store with each fit the minimum and maximum of every input it saw (shard count, weight sum per shard, max weight per shard) and refuse to use it for a decision whose planned inputs fall outside that box. [cite: paper:automated-empirical-performance-modeling]
- Treat a model fitted at one core or shard count as a tool for finding where scaling breaks, to be checked at the larger count, and not as a measurement of it. [cite: paper:automated-empirical-performance-modeling]
- Print the planned input range next to the fitted range in `make shard-plan-check` and fail the check when any input leaves it, saying that a canary run is required. [cite: paper:jit-defect-prediction-moving-target]
- Expect the fit to degrade when the thing it describes changes character: a change in the class of data the model sees is the same event as a model aging. [cite: paper:jit-defect-prediction-moving-target]
## Avoid
- Choosing a shard count from a prediction made outside the fitted box. [cite: paper:automated-empirical-performance-modeling]
- Reporting the predicted wall without the range it was fitted on, since a bare number reads as a measurement. [own: the 108 s figure in the 2026-12-16 decision note carried no range and was read as a measurement]
## Trade-offs
A range gate blocks some changes that would have been right; the cost is one canary run, which is bounded, against a reverted change that costs a day of master CI.

Reversal trigger: When 3 consecutive in-range predictions miss by more than the model's holdout p90 error, drop the gate's trust in the fit and refit before any decision. [own: 3 is an assumed count; the holdout error is printed by `make shard-model-fit ARGS="--holdout"`]
## Failure modes
- The fitted range is recorded for one input and the extrapolation happens on another. Detect by a check that every model input has a min and a max in the fit file.
- The range check passes on the sum and fails to notice the max moved. Detect by checking the box on all inputs, not on the prediction.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no model-validity gate. [tools: monorepo-root]
- A model-range gate in `scripts/shard-model.py`: none in tree.
