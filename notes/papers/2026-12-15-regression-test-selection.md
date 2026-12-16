# Regression test selection vs suite stamps

2026-12-15. Front: SE papers + CI/CD. Question: how does the repo's stamp/carry machinery (suite-stamp.sh, suite-inputs.tsv,
suite-inputs-check.sh) sit against the test-selection literature? Marks: **read** = opened today; **from abstract** = abstract and
Crossref metadata only; **secondary** = recalled.

## Mechanisms

- Ekstazi, Gligoric et al., ISSTA 2015 (`paper:ekstazi-regression-test-selection`). **Secondary** (metadata verified). Run each test
  class once, record the files it reads with a checksum of each, and rerun it only when a checksum changes. File level, not method
  level: cheaper and safer.
- STARTS, Legunsen et al., FSE 2016 (`paper:starts-static-regression-test-selection`). **Secondary.** Static: build the class
  dependency graph and select tests that reach a changed class. No run needed; unsafe under reflection and dynamic loading.
- Predictive Test Selection, Machalica et al., ICSE-SEIP 2019 (`paper:predictive-test-selection`). **From abstract** (read today:
  "99.9% of faulty changes are still reported"). A model over change and test features picks the tests. Probabilistic, needs history.
- Taming Google-Scale Continuous Testing, ICSE-SEIP 2017 (`paper:taming-google-scale-continuous-testing`, already registered).
  **Secondary.** Reverse dependencies from the build graph; soundness equals the quality of the declared deps.
- Luo et al., "An Empirical Analysis of Flaky Tests", FSE 2014 (`paper:empirical-analysis-flaky-tests`). **Secondary.** Async waits,
  concurrency and test-order dependence are the commonest causes. The Google Testing Blog flaky-tests post was **read** (grep) for the
  figures "1.5% of all test runs" flaky and "1 in 7 of the tests" failing occasionally without a code cause.
- Bazel remote caching (bazel.build/remote/caching). **Read** (grep, today). Action key = digest of input content + command + declared
  env + tool digests; an unrelated master move is a hit with no history logic.

## Where this repo stands

- Like Ekstazi and Bazel: dynamic file dependencies by strace (`suite-inputs-check.sh`, `benchmarks/suite-inputs.tsv`) and a CONTENT
  hash, not mtime (suite-stamp digest = sha256 of path + blob over the declared pathspecs).
- Content carry, **56db3cfc**: the stamp stores the manifest that fed its digest, so a rebase, an untracked file or a stale
  upstream ref no longer defeats it. Before it, carry was history-dependent (commit ancestry, clean anchor), which Ekstazi and Bazel
  never are.
- Landing preflight, **4b25c043**: stale suites are refreshed outside the lock; selection is unchanged.
- Gap found in the recon, not closed: 163 of 196 rows of `suite-inputs.tsv` are whole-repo (`.`), so those suites are selected by
  carry alone. The local stamp key has no tool, env or clock component (gate-run-cached has them).
- Recon found no case of a stale stamp passing because of a missed input (0 hits in STATE.md). That absence is not proof: a trace
  sees one path of execution.

## Open questions

1. Can the 163 whole-repo rows be narrowed (cd to a scratch dir first, then declare the real reads), biggest weight first? Falsifier:
   `suite-inputs-check.sh` goes RED UNDECLARED-READ when a declared path is dropped.
2. Should the stamp key include tool version and, for clock-dependent suites, the date, as Bazel's action key does? The 12-14
   time-bomb red (eval-promotion, expired allowance) is the evidence in kind.
3. Ekstazi's unsoundness cases (reflection, one path per trace) have an analogue in rare-branch reads; would a periodic full run
   measure how often a stamp lied?
4. Predictive selection needs failure history this repo does not keep as one table; the flake ledger could become that table.
