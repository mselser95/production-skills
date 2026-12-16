---
id: ci-flaky-test-handling-before-selection
cite: paper:empirical-analysis-flaky-tests
evidence: moderate
thresholds: derived
decision: whether to fix, quarantine or retry a flaky test, and why a selection or prediction scheme needs that decision made first
tools: none
alternatives: none
related: ci-test-selection-static-dynamic-predictive, ci-flaky-detection-under-load
---
## When
Preconditions: The CI records a pass or fail per test per run, a test can fail with no change to the code under test, and you can compute the share of runs that failed and then passed on the same head. [own: the flaky share needs same-head repeat results to be told apart from a real break]
Scale: A public engineering report put flaky runs at 1.5% of all test runs and about 1 in 7 tests failing occasionally with no code cause. [own: figures read from the Google Testing Blog flaky-tests post, grep only, not an indexed source]
## Choose
- Classify a flaky test by cause before choosing a remedy: asynchronous waits, concurrency and dependence on test order were the commonest causes in the study of open-source projects, and each has a different fix. [cite: paper:empirical-analysis-flaky-tests]
- Fix the order and shared-state causes by isolating the test, because they come from state left behind by an earlier test, and a retry would only hide them. [cite: paper:empirical-analysis-flaky-tests]
- Survey the causes before a remedy: the survey groups flaky tests by cause and by detection family (rerun, order-shuffle, static or learned features), and names async waits, concurrency and resource limits among the causes. [cite: paper:survey-of-flaky-tests]
- Detect order-dependent flakes by rerunning the suite in shuffled and isolated orders, and sort them from other flakes by that result. [cite: paper:idflakies-detecting-flaky-tests]
- Expose a concurrency flake by adding scheduling noise (CPU stress, delays) to the rerun, since a quiet host can hide the race. [cite: paper:shaker-concurrency-flaky-tests]
- Flag a failure as flaky without a rerun when the failing test's covered code did not change since the last pass, and use it as the cheap first filter. [cite: paper:deflaker-automatically-detecting-flaky-tests]
- Predict a flaky test from its static and coverage features to rank which ones to rerun or fix first, not to replace the rerun. [cite: paper:flakeflagger-predicting-flakiness]
- Quarantine a flaky test out of the blocking set but keep running it and publishing its result, so its history is kept and a fix can be seen. [own: a quarantined test that stops running cannot show it was repaired]
- Remove quarantined failures from the history a learned selector trains on, or label them, so the model keeps learning what a change breaks. [cite: paper:predictive-test-selection]
- Give a static selector the flaky list too, since a flaky failure on a selected test looks like a miss of the graph and sends effort the wrong way. [cite: paper:starts-static-regression-test-selection]
## Avoid
- Adding automatic retries to the blocking path as the cure; a retry hides the rate and the cause, and a rate you cannot see grows. [own: a hidden flaky rate cannot be ratcheted down]
- Counting the flaky failure of an unselected test as a selection miss in a recall figure, which moves work toward widening the selector for no gain. [cite: paper:predictive-test-selection]
## Trade-offs
Quarantine keeps the trunk moving but leaves a risk unwatched; fixing removes it and costs developer time per test. Treat the flaky share as a tracked number with a ceiling.

Reversal trigger: When the quarantined set grows past 5% of the suite for 2 consecutive weeks, stop quarantining and schedule fixes by cause. [own: 5% of the suite is an assumed bound, chosen so the unwatched part stays small]
## Failure modes
- A test is quarantined and never revisited. Detect with the age of the oldest quarantine entry, alerted at a set day count.
- A real regression hides in a quarantined test's failures. Detect with the failure rate of quarantined tests against their own baseline.
- An order-dependent test passes alone and fails in the suite. Detect by running the suite in a shuffled order on a schedule.
## Alternatives
- Retry layering for calls is covered by `resilience-patterns`, which is a different decision than test retry. [tools: resilience-patterns]
- A flaky ledger and a quarantine runner: none in tree.
