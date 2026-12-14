# Flake ledger: find flaky tests from the history, because the rule forbids the retry that would expose them

2026-12-13. Front: SE papers + CI/CD. Trigger: this repo's rule is "a flake is a finding, never a retry". Today four flakes
surfaced only by luck (an strace PTRACE_LISTEN race, grade_ops extras exiting 2, lint.sh REFERENCE exiting 1 under load, a
run-cut-subst alarm). Each was seen once, by someone who happened to read that log. With no retry there is no systematic
detector: the rule removes the usual one and puts nothing in its place. The literature has an answer that needs no re-execution:
read the history you already keep.

## What the literature says (own words)

- Micco, "Flaky Tests at Google and How We Mitigate Them", Google Testing Blog, 2016
  (https://testing.googleblog.com/2016/05/flaky-tests-at-google-and-how-we-mitigate.html). About 1.5% of all test runs flaked and
  almost 16% of tests showed some flakiness; the mitigation was to measure and track per-test flakiness and keep the flaky ones
  visible, not to hide them. Detection there leans on reruns, which is the part this repo forbids.
- Memon et al., "Taming Google-Scale Continuous Testing", ICSE-SEIP 2017 (https://research.google/pubs/taming-google-scale-continuous-testing/).
  A test is judged from its history across changelists: a verdict that flips with no relevant change in between is the signal,
  and the cost of acting on it is weighed against how often the test would catch a real failure.
- Bell et al., "DeFlaker: Automatically Detecting Flaky Tests", ICSE 2018 (https://dl.acm.org/doi/10.1145/3180155.3180164). Detects a
  flake with no rerun at all: a test that FAILED although none of the code it covers changed since it last passed cannot have
  failed because of a change, so it is flaky. This is the exact shape of the ledger below, with "declared inputs of the suite"
  standing in for DeFlaker's coverage of the test.
- Kowalczyk et al., "Modeling and Ranking Flaky Tests at Apple", ICSE-SEIP 2020 (https://dl.acm.org/doi/10.1145/3377813.3381370).
  (The brief attributed this score to Meta; it is Apple's paper. Meta has its own, separate "probabilistic flakiness score" write-up
  in its engineering blog, which I did not re-read for this note.) Apple's model uses only the pass/fail history per test across
  commits, estimates how likely a test is to flip when the code did not change, and RANKS tests by that estimate so humans fix the
  worst first. History is enough; no instrumentation.
- Alshammari et al., "FlakeFlagger: Predicting Flakiness Without Rerunning Tests", ICSE 2021
  (https://ieeexplore.ieee.org/document/9402098). Classifies a test as flaky from static and dynamic features (test smells, coverage,
  execution time) with no rerun at prediction time; its LABELS came from rerunning each test thousands of times, so it trades the
  rerun for a model that needs a labelled corpus. Useful as a second opinion later; not usable here without that corpus.
- Root causes, for triage of what the ledger finds: Luo et al., "An empirical analysis of flaky tests", FSE 2014
  (https://dl.acm.org/doi/10.1145/2635868.2635920): async waits, concurrency, test-order dependence dominate. Today's four fit
  (a ptrace race, a load-dependent timing exit, an alarm).

## What this repo does with it (`scripts/flake-ledger.py`)

The evidence the CI already writes is the history: `results.tsv` per selftest shard (suite, exit code, commit, evidence text),
`cache-keys.tsv` (a digest of the suite's declared inputs), `suite-inputs.tsv` (the declared pathspecs). Over the last N master
runs, for each suite, take its observations in order and cut the chain wherever the inputs differ (equal digest, same commit, or an
empty `git diff` over the suite's pathspecs says "same"; anything else cuts). A PASS and a FAIL inside one chain is a flake, as in
DeFlaker. A red that turns green only because the inputs changed in between is a fix; a failure with no green on the same
inputs is a failure. `benchmarks/flake-ledger.tsv` lists suite, case, first/last seen, flips, runs and the run ids; `make
flake-ledger` rebuilds it by hand, weekly. Nothing is rerun.

## Limits, said plainly (what this does NOT prove)

- Recall is bounded by what failed in the window: a flake that did not fire in N runs is invisible. The ledger finds flakes after
  they have bitten, which is all a no-retry rule can ask of history. It is not a proof a suite is stable.
- Suite granularity. `results.tsv` has an exit code per suite, not per case. The case column is the `FAIL ...` text of the failing
  line when there is one, else `-`.
- Cached suites do not run, so they are not observed; a cut chain (an input changed) can hide a flake that would have shown on
  the next run. Conservative on purpose: a false row costs a look, a false absence costs a flake.
- A failure caused by host load (a shared runner) looks like a flake, and is one: the suite's verdict depends on something that is
  not its input.
- Artifacts expire (90 days default) and a cancelled run uploads partial lines; both only shrink the sample.
- The links above were written from memory and not re-fetched in this session; check a DOI before citing it elsewhere.
