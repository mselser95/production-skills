# Flaky tests under load

2026-12-16. Front: SE papers. Question: the repo fixed five timing-dependent test verdicts in two days. What does the flaky-test
literature say about their causes and about detecting them, and which detection technique does the repo lack? Marks: **read** =
source body opened today; **from metadata** = title, authors, venue and DOI confirmed through Crossref today, mechanism recalled,
not checked against the body. **No paper body was read today**, so none is marked read; the mechanisms below are secondary.

## Mechanisms

- Luo et al., FSE 2014 (`paper:empirical-analysis-flaky-tests`, already registered). Classified root causes in fixed flaky tests of
  open-source projects; async wait, concurrency and test-order dependence were the commonest. From metadata.
- Parry, Kapfhammer, Hilton, McMinn, "A Survey of Flaky Tests", TOSEM 2021 (`paper:survey-of-flaky-tests`). From metadata. A survey
  of causes, costs, detection and repair; it groups detection into rerun, order-shuffle and feature-based families.
- Lam et al., iDFlakies, ICST 2019 (`paper:idflakies-detecting-flaky-tests`). From metadata. Rerun a suite in shuffled and isolated
  orders; a test that flips with order is order-dependent, one that flips with the order fixed is not.
- Silva, Teixeira, d'Amorim, Shaker, ICSME 2020 (`paper:shaker-concurrency-flaky-tests`). From metadata. Add scheduling noise
  (stress on the host, delays at synchronization points) to a rerun so a timing-dependent test fails more often than on a quiet host.
- Bell et al., DeFlaker, ICSE 2018 (`paper:deflaker-automatically-detecting-flaky-tests`). From metadata. A failing test whose
  covered code did not change since the last pass is flagged flaky with no rerun.
- Alshammari et al., FlakeFlagger, ICSE 2021 (`paper:flakeflagger-predicting-flakiness`). From metadata. Predict flakiness from
  static and coverage features instead of reruns.
- Dropped: none failed verification (the survey needed a DOI lookup: 10.1145/3476105).

## Map to this repo's fixes

| Cause class (Luo, Parry) | Repo fix | Rule |
|---|---|---|
| async wait: a poll ends on a clock | 1d8f31a1, 3847bfd3: service-java `jw_ready`/`jw_line` end on the exit of the emitting process; the 60 s poll is a hang guard only | poll-no-liveness; EVENT-NOT-CLOCK in `prod-implement/SKILL.md` |
| async wait: signal before ready | ff1f6882: signal sweep accepts the interpreter's KeyboardInterrupt at the script's first statements | EVENT-NOT-CLOCK |
| resource-dependent: cpu/wall ratio band | 1d8b3b03: run-once-selftest asserts CPU work and ratio order, no band (busy ratio 0.39 on a loaded runner) | assert an order, not a contention-dependent band |
| resource-dependent: wall-clock throughput | 32ec1c21: TestRun_DividesThroughputByTheFullOfferedWindow on a virtual clock | virtual clock over wall clock |
| unreproduced intermittent under host load | monorepo-root-ci part a ("per-language branches") | none yet: it was found, not provoked |

## What the repo lacks

- Shaker-style noise as a standing detector. The "16 busy-loops" proofs run once, by hand, per fix, to show a fixed test survives;
  they do not run on every suite to find a test that does not. Of the five fixes, four were found by a red on master, one by luck.
- iDFlakies-style order shuffle of the selftests: no scheduled run in a shuffled or isolated order.
- DeFlaker-style check: a red on a head whose covered inputs are unchanged since a green is not flagged flaky automatically.
- A flaky ledger with a rate (card `ci-flaky-test-handling-before-selection`, Alternatives: none in tree).

Not validated: no paper body read; the Shaker and DeFlaker mechanisms are recalled, and their reported effect sizes are not
cited. The mapping of fixes to cause classes is this repo's own reading of the five commit messages.
