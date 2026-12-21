# Checks that pass without checking anything (2026-12-21)

Related: `notes/papers/2026-12-12-mutant-real-fault-coupling.md` (mutants as a stand-in for the faults that reached
master; source 9 here is the same question from the literature side). Question: six gates in this repo went green while judging nothing. What does the research on assertion-free and vacuous
tests, flaky tests and test oracles say about why, and what rule would have turned each one red?

## 1. Sources
Cited from memory, authors and year as known; no DOI or URL is given because none was re-checked here.
1. van Deursen, Moonen, van den Bergh, Kok, "Refactoring Test Code" (XP 2001). Origin of the "test smell" term; names
   smells such as the test that asserts too little. A smell is a property of the test, visible without running it.
2. Garousi, Kucuk, "Smells in software test code: a survey of knowledge in industry and academia" (J. Systems and
   Software, 2018). Catalogues the smells and the detection tools; "unknown test" / assertion-free tests are in the list.
3. Bavota, Qusef, Oliveto, De Lucia, Binkley, "Are test smells really harmful? An empirical study" (Empirical Software
   Engineering, 2015). Smelly tests correlate with harder maintenance. Tufano et al., "An empirical investigation into
   the nature of test smells" (ASE 2016): smells arrive with the test, they are not introduced later by decay.
4. Luo, Hariri, Eloussi, Marinov, "An empirical analysis of flaky tests" (FSE 2014). 201 fixing commits from 51 Apache
   projects. Leading root causes: async wait, concurrency, test-order dependence; also environment, time, IO.
5. Parry, Kapfhammer, Hilton, McMinn, "A survey of flaky tests" (ACM TOSEM, 2021). Taxonomy of causes, detection
   (rerun, order shuffling, static) and mitigation. A flaky test is one whose verdict is not a function of the code.
6. Barr, Harman, McMinn, Shahbaz, Yoo, "The oracle problem in software testing: a survey" (IEEE TSE, 2015).
   Weyuker, "On testing non-testable programs" (The Computer Journal, 1982) for the original statement.
   An oracle is whatever decides pass or fail; no oracle, no test, however much code it runs.
7. Schuler, Zeller, "Checked coverage: an indicator for oracle quality" (Software Testing, Verification and Reliability,
   2013). Statement coverage counts code that ran; checked coverage counts code whose result reached an assertion.
8. Inozemtseva, Holmes, "Coverage is not strongly correlated with test suite effectiveness" (ICSE 2014). Running the code
   is not checking it; once suite size is controlled, coverage predicts little.
9. Just, Jalali, Inozemtseva, Ernst, Holmes, Fraser, "Are mutants a valid substitute for real faults in software testing?"
   (FSE 2014). Detecting mutants correlates with detecting real faults; the standard way to measure oracle strength.
10. Google Testing Blog, "Flaky tests at Google and how we mitigate them" (2016); already used in
    `2026-12-11-ci-duration-budgets.md`. Verdicts should come from measured rates, not impressions.
11. (unverified) Several tool papers on detecting assertion-free tests statically (for example "tsDetect"-style smell
    detectors, Peruma et al., c. 2020). Named only as a pointer; title and venue not confirmed.

## 2. Reading
- A vacuous test is the oracle problem in its degenerate form: the test runs, reports a verdict, and the verdict is
  independent of the behaviour (6, 7, 8). Smell research treats this as detectable from the test text (1, 2); the
  cure it implies is a negative control, because only a failing case shows the oracle is wired.
- A flaky test and a vacuous test are mirror faults: flaky = verdict varies with the same code (4, 5); vacuous = verdict
  never varies with different code. Both break the gate's meaning, and both go unseen while the result stays green.
- Mutation analysis (9) is the accepted measure of oracle strength, and it is a planted-fault test by construction.
  `2026-12-12-mutant-real-fault-coupling.md` tests that claim on this repo: which of the faults that reached master a
  mutant of the repo's own classes would have caught. The recommendations below are that coupling applied to gates.
  Nothing in 1-10 is specific to gates written in shell; the repo's gates are tests whose subject is other code.

## 3. Measured here, 2026-12-21
Each row: what went green, what it judged, and the class from above.
| # | Gate | Why it judged nothing | Class |
|---|------|----------------------|-------|
| 1 | hermeticity check `find /tmp` | on macOS /tmp is a symlink, so find lists the link and descends nowhere; saw no files. Fixed with `find -H` plus a case that plants a real file | oracle never sees the subject (6) |
| 2 | train gate "shellcheck ok" | linted a different file set than the one the branches changed; 9 branch tips were lint-red | wrong input set, checked coverage 0 (7) |
| 3 | mutation-baseline gate | passed basenames to a tool that expects paths; the tool matched nothing and judged no file | zero-sample pass, assertion-free (2) |
| 4 | master check with `$(...)` in a step name | the command substitution reset `$?`, so the check always saw success | oracle value overwritten (6) |
| 5 | complexity bound, ratio 0.27 | timings were noise-dominated, so the bound held for any input | flaky-input oracle, too weak to fail (4, 5) |
| 6 | registry rows with literal `t` for TAB | every gate that parsed by TAB read one field and skipped the row | silent parse miss, vacuous pass (2, 8) |

Common shape: in all six the count of items judged was zero or irrelevant, and nothing printed that count. The suites
stayed green because green was the default state and no case existed that had to turn them red.

## 4. Recommendations (each is a test)
1. Planted-failure case per gate. A selftest feeds each gate one input that must fail (a real file under a symlinked
   dir, a lint-red file, a row with `t`) and asserts non-zero. Test: delete the gate's core comparison; its selftest must
   go red. Run with `prove-mutation.sh`-style mutation, not by reading.
2. Gates print what they judged and fail on N=0. Every gate emits `judged N <unit>` and exits non-zero when N is 0 or below
   a declared floor. Test: run each gate on an empty tree; rc must be non-zero and the line must show N=0.
3. The judged set equals the changed set. A gate that claims a scope (a branch's files, the registry rows) compares its list
   with an independent `git diff --name-only` / row count and fails on a difference. Test: add a file outside the gate's
   glob; the gate must report it or fail.
4. Timing checks use CPU-time complexity ratios with a minimum sample. Require at least K repeated runs and a spread under
   a stated limit, else the result is "inconclusive" and fails closed. Test: inject noise (stress-suite); a bound whose
   ratio moves more than the limit must fail, not pass.
5. Exit-status discipline. No `$(...)` between a command and the read of `$?`; shell gates run with `set -euo pipefail` and a
   shellcheck rule for it. Test: a fixture whose step name contains `$(true)` over a failing command must still go red.
