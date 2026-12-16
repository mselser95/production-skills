---
id: ci-model-refit-window-and-variance
cite: paper:jit-defect-prediction-moving-target
evidence: moderate
thresholds: derived
decision: how old a fitted CI timing model may be before a decision uses it, and how much run-to-run spread a comparison must allow for
tools: none
alternatives: none
related: ci-model-fitted-range-gate, ci-model-canary-before-change, ci-shard-count-queue-and-makespan-floor
---
## When
Preconditions: a model is fitted on past CI runs and then used to choose a setting for later runs, while the suites, their weights and the hosted runners keep changing.
Scale: the shard model's p90 error went from 15.5 to 29.3 s over 736 samples at the 75b354e0 reweigh, and the measured suite medians summed to 1.12x the weights at the 16-shard check. [own: figures from the 75b354e0 commit message and `notes/cycles/2026-12-16-ci-wall-trend.md`]
## Choose
- Stamp each fit with the date of its newest run and refuse a decision from a fit older than the window set in the fit file; the study found models dropped considerably one year after training and advised retraining on data from within three months. [cite: paper:jit-defect-prediction-moving-target]
- Fit on a long enough history to be steady, since six months or more of data resisted period-specific fluctuations in the study, and on a sliding window short enough to follow the change; here the choice is the last 12 green runs plus the date stamp. [cite: paper:jit-defect-prediction-moving-target]
- Compare a new setting with a baseline of repeated runs and report the spread, because performance on shared hosted capacity varies with multitenancy and differs between providers. [cite: paper:iaas-performance-variation-predictability]
- Refit the weights in `benchmarks/selftest-weights.tsv` with `make weights-from-ci` before a model decision, so the input weights are not the stale part. [own: the 1.12x ratio of measured to listed weights at the 2026-12-16 check]
- Record the canary's runs and their spread in the same cycle note as the prediction. [cite: paper:continuous-experimentation-practice]
## Avoid
- Reading a single run as evidence for or against a model. [cite: paper:iaas-performance-variation-predictability]
- Carrying a fit across a reweigh or a runner-image change without a refit. [cite: paper:jit-defect-prediction-moving-target]
## Trade-offs
A short window follows change but is noisy; a long one is steady but late. The date stamp makes the choice visible and does not remove it.

Reversal trigger: When 2 refits in a row differ from the previous coefficients by less than the holdout error, lengthen the refit interval. [own: 2 refits is an assumed count]
## Failure modes
- The fit file has no date and an old fit is used silently. Detect by a check that the fit file carries its newest-run date.
- A reweigh lands after the fit and the model still reads the old weights. Detect by comparing the fit's weights digest with the current table.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no fit-age check. [tools: monorepo-root]
- A fit-age gate on `benchmarks/shard-model.tsv`: none in tree.
