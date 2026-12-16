---
id: ci-test-selection-static-dynamic-predictive
cite: paper:ekstazi-regression-test-selection
evidence: moderate
thresholds: derived
decision: how a CI selects the tests to run for a change: static dependency graph, dynamic file dependencies recorded by a trace, or a model trained on failure history
tools: none
alternatives: none
related: ci-flaky-test-handling-before-selection
---
## When
Preconditions: The suite is too slow to run whole on every change, each test or suite can be run on its own, and you can list which input files each test reads (by a trace) and which tests failed on recent trunk runs. [own: all three families need either a dependency source or a failure history, so check which one you hold]
Scale: This repository's stamp machinery declares inputs for 196 suites, and 163 of those rows are whole-repo, so they are selected by carry alone. [own: 163 of 196 rows of benchmarks/suite-inputs.tsv, counted in notes/papers/2026-12-15-regression-test-selection.md]
## Choose
- Select at file level from a recorded trace of what each test reads, keyed on a content checksum of every file, and rerun a test only when a checksum changed; the file level costs less to keep than method level and loses little. [cite: paper:ekstazi-regression-test-selection]
- Use a static class or module dependency graph when no run history exists yet or tracing is not possible, and accept that reflection and dynamic loading hide edges from it, so it can miss a test that should have run. [cite: paper:starts-static-regression-test-selection]
- Use a learned selector only when the project keeps a failure history per test and change; the published system still reported 99.9% of faulty changes while cutting the tests run, so the safety figure is measured, not assumed. [cite: paper:predictive-test-selection]
- Pick the family by what you can audit: a trace and a static graph are deterministic and explainable per test, a model is probabilistic and needs a recall measurement on every retrain. [own: determinism decides whether a skipped test can be explained to a developer]
- Keep a periodic full run behind any selector and count how often it found a failure the selector skipped; that count is the selector's real miss rate. [own: one trace sees one execution path, so the miss rate has to be measured and cannot be derived]
## Avoid
- Trusting a static graph in a codebase that loads code by name at run time, because the edges it cannot see are exactly the ones that break. [cite: paper:starts-static-regression-test-selection]
- Keying selection on file modification time or on commit ancestry, which a rebase or a fresh checkout defeats; a content digest of the declared inputs does not depend on history. [cite: paper:ekstazi-regression-test-selection]
- Training a predictor on a history that holds flaky failures as real ones, since the model then learns to select the flaky tests and not the ones a change broke. [cite: paper:predictive-test-selection]
## Trade-offs
Trace and static selection are safe by construction up to what they can see and need upkeep of the dependency data; prediction needs no graph but needs history and a recall check. Whole-repo input rows turn selection into carry only.

Reversal trigger: When the periodic full run finds a failure the selector skipped in 2 of 10 consecutive runs, narrow the whole-repo rows or move to a broader selection before trusting skips. [own: 2 of 10 is an assumed tolerance, set because a skip that is wrong one run in five costs more than the run it saved]
## Failure modes
- A file the test reads is missing from its declared inputs, so a stale result is reused. Detect with the input check that traces reads and fails on an undeclared one.
- A model drifts after a large refactor and its recall falls. Detect with the share of post-submit failures that the selector had skipped, tracked per week.
- The selector reports a green carry for a suite whose real input is the clock or a tool version. Detect by a full run on a schedule and a diff of its verdict against the carried one.
## Alternatives
- `monorepo-root` is the nearest module and holds the repository layout; it ships no test selector. [tools: monorepo-root]
- Static graph, trace or predictor tooling itself: none in tree.
