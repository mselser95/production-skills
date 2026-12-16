---
id: ci-flaky-detection-under-load
cite: paper:shaker-concurrency-flaky-tests
evidence: moderate
thresholds: derived
decision: which detection technique to run on a suite whose tests pass on a quiet host and fail under CPU contention or a different order
tools: none
alternatives: none
related: ci-flaky-test-handling-before-selection
---
## When
Preconditions: a test failed once on a shared or loaded host and passed on rerun, and the cause is a wait, a race or a resource limit rather than a code change. [own: a wait or race is the case where a quiet rerun shows green]
Scale: a loaded shared host ran about 10 agents at once while these five fixes landed, so the same suite saw very different contention between runs. [own: from this repo's own 2026-12 record, not an indexed source]
## Choose
- Rerun the suspect test under scheduling noise (CPU busy-loops, delays at waits) to provoke the failure on purpose, instead of waiting for a loaded host to do it. [cite: paper:shaker-concurrency-flaky-tests]
- Rerun the suite in shuffled and isolated orders to separate an order-dependent test from a timing-dependent one. [cite: paper:idflakies-detecting-flaky-tests]
- Check first whether the failing test's covered code changed since its last pass; if not, the failure is a flake candidate with no rerun. [cite: paper:deflaker-automatically-detecting-flaky-tests]
- Rank the candidates by a feature-based flakiness prediction when reruns are too costly to run on every test. [cite: paper:flakeflagger-predicting-flakiness]
- Pick the remedy from the cause class the survey lists (wait, concurrency, order, resource), never a retry. [cite: paper:survey-of-flaky-tests]
## Avoid
- Proving a fix only under load applied once by hand; the same noise is not run to find the next flake. [own: a one-off proof detects nothing in the other tests]
- Adding a retry to the blocking path to make a timing flake pass; it hides the rate and the cause. [own: a hidden flaky rate cannot be ratcheted down]
## Trade-offs
Noise reruns cost host time and can themselves starve a shared host; bound the noise to children the run kills and run it on the suspect set, not the whole suite.

Reversal trigger: When a noisy rerun of the suspect set finds no new failure in 3 consecutive runs, stop adding noise and return to the plain rerun. [own: 3 runs is an assumed bound]
## Failure modes
- The noise is too light to expose the race. Detect by a known racy test that must go red under it.
- Noise processes outlive the run and load the host. Detect by a process count after the run.
## Alternatives
- A scheduled noisy or shuffled rerun of all selftests: none in tree.
