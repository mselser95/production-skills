# Statistical power of small paired A/B evals of agent skills (2026-12-21)

Related: `notes/cycles/2026-12-12-eval-power.md` (reps per task and false-promotion rates for the dev runs; this note is
the paired n=28 held-out case), and the eval-validity papers `notes/papers/2026-12-11-eval-validity.md`,
`notes/papers/2026-12-13-agent-eval-validity.md` and `notes/papers/2026-12-16-eval-construct-validity.md`.

Question: with n=28 held-out pairs, what can a paired skill-vs-bare comparison actually show, which test should we
report, and what do the published works say about evaluating LLM agents on few tasks? Sources are cited from memory;
nothing was fetched this session, so URLs and DOIs are omitted and uncertain details are marked (unverified).

## 1. Our numbers (from STATE.md, p351)
- n=28 pairs. Minimum detectable effect (MDE) at 80% power: H1 one-sided 0.26 (d=0.3), 0.31 (d=0.4), 0.34 (d=0.5);
  nothing detectable at d<=0.2. H1b with Holm: 0.35 (d=0.4), 0.40 (d=0.5). A 20-point gap needs 50 pairs one-sided or
  73 two-sided with Holm at d=0.3 (exact McNemar power, `mcnemar_power.py`).
- Observed: skill vs bare McNemar b5 c5, one-sided p 0.623; other arms p 0.18 to 0.39. Result: not decidable.

## 2. Sources
1. Cohen, "Statistical Power Analysis for the Behavioral Sciences" (2nd ed., Erlbaum, 1988). Power = P(reject | true
   effect); 0.80 is the convention; effect-size conventions d=0.2/0.5/0.8 (small/medium/large) are rules of thumb
   Cohen himself called arbitrary. Our d=0.3 to 0.5 rows sit in this frame.
2. Button, Ioannidis, et al., "Power failure: why small sample size undermines the reliability of neuroscience",
   Nature Reviews Neuroscience, 2013. Low power lowers the chance of finding a true effect and also inflates the
   effect of the "significant" results that do appear (winner's curse). Median power figures (unverified).
3. McNemar, "Note on the sampling error of the difference between correlated proportions or percentages",
   Psychometrika, 1947. The test for paired binary outcomes; only discordant pairs (b, c) carry information.
4. Dixon and Mood, "The statistical sign test", JASA, 1946. Exact sign test: binomial(b+c, 0.5) on discordant pairs.
5. Wilcoxon, "Individual comparisons by ranking methods", Biometrics Bulletin, 1945. Signed-rank test: uses magnitudes,
   so it needs a graded per-pair score, not a pass/fail bit; its tie handling changes p (unverified in detail).
6. Efron and Tibshirani, "An Introduction to the Bootstrap" (Chapman and Hall, 1993); Efron, "Bootstrap methods:
   another look at the jackknife", Annals of Statistics, 1979. Percentile and BCa intervals; coverage at small n is
   too narrow and the resampling distribution is coarse (unverified numbers).
7. Holm, "A simple sequentially rejective multiple test procedure", Scandinavian Journal of Statistics, 1979.
   Controls family-wise error uniformly better than Bonferroni, no independence assumption.
8. Benjamini and Hochberg, "Controlling the false discovery rate", JRSS B, 1995. FDR control; assumes independence or
   positive dependence (stated from memory).
9. Dror, Baumer, Shlomov, Reichart, "The Hitchhiker's Guide to Testing Statistical Significance in NLP", ACL 2018,
    and "Deep dominance", ACL 2019. Pick the test from the data's scale; do not default to a t-test on scores.
10. Card, Henderson, Khandelwal, Jia, Mahowald, Jurafsky, "With Little Power Comes Great Responsibility", EMNLP 2020.
    Typical NLP test sets are underpowered for the gains claimed. Exact fractions (unverified).
11. Miller, "Adding Error Bars to Evals: A Statistical Approach to Language Model Evaluations", Anthropic, 2024.
    Report standard errors and CIs; use paired differences; cluster related questions; run a power analysis first.
12. Madaan et al., "Quantifying Variance in Evaluation Benchmarks", 2024 (author list unverified). Seed-to-seed
    variation in benchmark scores can be comparable to claimed gains.
13. Kapoor, Stroebl, Siegel, Nadgir, Narayanan, "AI Agents That Matter", 2024. Single-run agent results mislead.
14. Liang et al., "Holistic Evaluation of Language Models" (HELM), 2022; Ouyang et al., 2022 and Atil et al., 2024 on
    run-to-run nondeterminism of LLM APIs even at temperature 0 (the nondeterminism citation is unverified).

## 3. Why a null at n=28 is not evidence of no difference
- Power is the chance of seeing a difference that exists. Below the MDE it is under 80%, and at d<=0.2 it is close to
  the false-positive rate; "p = 0.62" at b5 c5 fits a true gap of zero and a true gap of 0.15 alike (1, 2).
- The honest statement is the interval: the CI on the paired difference is wide (on the order of plus or minus 0.25 at
  b+c=10); it must be read as "gaps bigger than about 0.25 are unlikely", and only that.
- An equivalence claim ("skill is no worse") needs a different test (TOST) with a preregistered margin and a larger n.
  We did not preregister one; our result is "not decidable", not "equal" (10, 11).
- A significant result at this n is also suspect: it is an inflated estimate on average (2).

## 4. Which test
- Paired binary pass/fail: exact McNemar (= sign test on discordant pairs, 3, 4). Exact, no normal approximation, and
  concordant pairs drop out. It cannot use how far apart a pair is. Power depends on the number of discordant
  pairs, not n: with 28 pairs and ~35% discordance we see b+c about 10.
- Graded score (rubric, cost, turns): Wilcoxon signed-rank (5) if differences are roughly symmetric, else the sign test.
- Bootstrap CI (6): resample whole pairs, never cells. Good for a graded score or a ratio; poor for b+c about 10
  because the resampling distribution is discrete and lumpy. For binary pairs prefer an exact or score interval.
- Report the exact test and an interval together; they answer different questions (is there a signal, how big can
  it be). Sequential designs (p351/p378 looks at 25/50/75/100) count discordant pairs, not total pairs.

## 5. Multiple comparisons across tasks
- Preregistering one primary contrast and the forking-paths rule are in `2026-12-16-eval-construct-validity.md`; paired
  differences and error bars (Miller, source 11) are in `2026-12-11-eval-validity.md`. Only what is new here: Holm (7)
  for a handful of arm contrasts, Benjamini-Hochberg (8) only for a wide screening list, and the cost is real power: our
  H1b with Holm raised the MDE from 0.31 to 0.35 at d=0.4. Choosing behaviour_pass over format_pass (16/27 vs 2/26)
  after seeing results is a comparison too.

## 6. Variance across seeds and LLM nondeterminism
- Prompt-format and run-to-run sensitivity are covered in `2026-12-13-agent-eval-validity.md` (rows 4 and 9). The point
  that is specific to a small paired set: count repeated runs of one task as a cluster, not as extra independent pairs,
  record k of N per cell, treat a cell lost to infra as missing (bound the best-case p over its completions), and
  estimate seed spread from an A-vs-A control before trusting a gap of that size (12, 13).

## 7. Rules for this repo's eval reports
1. Always report the MDE for the n actually run, and the CI on the paired difference, beside the exact test; never
   only a p-value, and never "no difference" without the MDE next to it.
2. A null below the MDE is worded "not decidable at n=28 (MDE 0.26 to 0.34)". Equality or non-inferiority claims
   need a preregistered margin and a TOST at a power-planned n.
3. Preregister one primary metric and one primary contrast; every other arm or metric is a Holm family with the
   adjusted p shown, and post-hoc cuts are labelled exploratory.
4. Resample and analyse by pair; count repeated runs of one task as a cluster; report k of N per cell, and list
   missing cells with the best-case p over their completions.
5. Run an A-vs-A control for the seed spread whenever a new metric or grader is introduced; if the control gap
   exceeds half the claimed effect, the eval is not decisive.
