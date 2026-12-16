---
id: ci-model-canary-before-change
cite: paper:continuous-experimentation-practice
evidence: moderate
thresholds: derived
decision: how a CI change that a model predicts to be an improvement is rolled out when the prediction lies outside the data the model was fitted on
tools: none
alternatives: none
related: ci-model-fitted-range-gate, ci-shard-count-queue-and-makespan-floor, ci-model-refit-window-and-variance
---
## When
Preconditions: a change to the shard count, the runner mix or the pool size is predicted to help by a model whose fitted range does not contain the new setting, and the change can be run on a subset of runs before it replaces the old one.
Scale: the 16-shard change reached master directly on a prediction (run wall 270 s expected) and the first 7 runs measured a median of 418 s, against 334 s at 32 shards, before it was reverted. [own: figures from `notes/cycles/2026-12-16-ci-wall-trend.md`, measured on master CI runs]
## Choose
- Run the new setting on a subset of runs first, for example a branch or a workflow dispatch with its own `EVIDENCE_SHARDS`, and compare against the last 12 green runs of the old setting before it replaces them. [cite: paper:continuous-experimentation-practice]
- Treat the change as a canary or gradual rollout: the data on the experimental version decides, and the model's prediction is the hypothesis. [cite: paper:continuous-experimentation-practice]
- Fix before the run the quantity compared (run wall median and max shard), the baseline window and the number of runs, and log them in the cycle note. [own: the baseline of 12 green runs and the 7 runs are the numbers used on 2026-12-16]
- Use the canary's measured shards as new fit data so the next prediction at that count is in range. [cite: paper:automated-empirical-performance-modeling]
## Avoid
- Merging a shard-count change to master on a prediction outside the fitted range and measuring it there, since every PR then pays for the error. [own: the 7 slower runs on master on 2026-12-16]
- Reading a canary of 2 or 3 runs as a verdict, since host runner mix varies from run to run. [cite: paper:iaas-performance-variation-predictability]
## Trade-offs
A canary costs a few runs and a day of calendar time; skipping it costs the master wall of every PR for as long as the change stays.

Reversal trigger: When the model's holdout p90 error at the new count stays under the improvement it predicts for 3 refits, allow the model to decide in that range without a canary. [own: 3 refits is an assumed count]
## Failure modes
- The canary runs on a quiet day and the cap of 20 hosted jobs is not hit. Detect by recording the queue time per run beside the wall.
- The canary is compared with a stale baseline. Detect by taking the baseline from the last 12 green runs at decision time.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no canary workflow for CI settings. [tools: monorepo-root]
- A canary workflow for `.github/workflows/pr.yaml` settings: none in tree.
