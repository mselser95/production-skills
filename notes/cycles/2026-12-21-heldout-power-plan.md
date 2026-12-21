# Held-out A/B power plan, preregistered (p647, 2026-12-21)

Script: `benchmarks/eval/power_plan_p647.py` (exact DP, stdlib, no simulation, no network; `--check` for the invariants, `order` for the run
order, `--recount` to re-derive the pool from git). Selftest: `scripts/tests/power-plan-p647-selftest.sh`. Frozen prereg:
`benchmarks/eval/prereg/2026-12-21-heldout-skill-vs-superpowers.yaml`. Pool: `benchmarks/eval/power-p647-pool.tsv`. The design under analysis
is `sequential_mcnemar.py` as shipped (looks at 25/50/75/100 TOTAL pairs, two-sided bounds 0.0007/0.0075/0.0225/0.0599, non-binding futility
at looks 1 and 2); the stratified test is `report.py mh_paired` (CMH over language).

## What the pool is (a correction to the brief)
Counting NEW `task.json` files with `git show <sha> --name-status` on the fourteen commits gives **96 tasks, not about 120**: 12 commits add
8 tasks each; `30391f2f` (grader stdout bound) and `1dfc80dc` (CWE in the review summary) only modify graders and add none. No task id repeats
and none is on the base `4990314b`.

| language | tasks | family | tasks |
|---|---|---|---|
| python | 37 | architect | 16 |
| go | 16 | implement (go 7, rust 6, python 3) | 16 |
| markdown | 16 | db-expert (sql) | 12 |
| sql | 12 | ops (python) | 12 |
| yaml | 8 | incident, review (go), spec (yaml), test-synth | 8 each |
| rust | 6 | bootstrap (py 2, go 1, node 1), curate (py) | 4 each |
| node | 1 | | |

The schedule's last look is 100 but the pool has 96. With the last look cut to 96 and the shipped bounds, type-I over q = 0.2..0.6 is
**0.0492** (futility ignored, the guarantee), so the schedule is kept with look 4 at 96.

## Assumptions (stated, not measured)
Discordance D = P(the two arms disagree on a task) = **0.30**, grid 0.20 / 0.30 / 0.40. D cannot be below the gap (0.15). At D = 0.30 the observed
0.74 vs 0.59 is p10 = .225, p01 = .075, p11 = .515 (phi 0.36); D = .20 is phi 0.60, D = .40 is phi 0.13. The prior pass is the only evidence and it has
p = 0.15 to 0.19, so D is a mid-grid choice. Cost USD 0.31 per cell; cap USD 125. Skill vs bare effects (+0.05, +0.10) are hypotheses: the prior
pass had 0.74 vs 0.73.

## Required n (80% power, two-sided alpha 0.05)
Cumulative power of the sequential design by look (25/50/75/100) and the exact fixed-sample n (first n reaching 80% / first n from which it holds), at
D = 0.30 unless noted.

| comparison | D | power 25/50/75/100 | E[pairs] | fixed-sample n |
|---|---|---|---|---|
| skill vs superpowers (+0.15) | .20 | 0.000/0.266/0.736/0.902 | 70.6 | 72 |
| skill vs superpowers (+0.15) | **.30** | 0.001/0.163/0.465/**0.730** | 75.3 | **112** |
| skill vs superpowers (+0.15) | .40 | 0.002/0.111/0.343/0.609 | 76.2 | 147 |
| skill vs bare +0.10 | .20 / **.30** / .40 | 0.530 / **0.380** / 0.308 at look 4 | 75 / 74 / 73 | 168 / **249** / 329 |
| skill vs bare +0.05 | .30 | 0.116 at look 4 | 63 | **975** |

So 80% is not reachable inside the 100-pair schedule at D = 0.30 for any of the three (only skill vs superpowers at D <= .20, and skill vs bare +0.10
at none). The fixed-sample numbers are out of schedule (one look, no early stop) and are the honest "needed n". With the last look at 96:
skill vs superpowers 0.715 (D=.30), 0.89 (D=.20); skill vs bare +0.10 0.366; +0.05 0.11.

## Cost against the USD 125 cap (2 arms = pairs x 2 x 0.31)
| comparison (D=.30) | expected (sequential) | worst case at 96 | fixed-sample n | fits? |
|---|---|---|---|---|
| skill vs superpowers | USD 46.7 (75 pairs) | USD 59.52 | 112 pairs, USD 69.44 | yes |
| skill vs bare +0.10 | USD 45.9 | USD 59.52 | 249 pairs, USD 154.38 | **no** |
| skill vs bare +0.05 | USD 39.2 | USD 59.52 | 975 pairs, USD 604.50 | **no** |

Running them on the SAME tasks shares the skill cells: skill + superpowers + bare is 3 arms = USD 89.28 at 96; with agent-skills 4 arms = USD 119.04.
Two separate 2-arm runs at 96 are also USD 119.04. Sharing buys no power for the bare comparison.

## Stratification (CMH over language, and family)
`mh_paired` sums the discordant counts over strata, so for a fixed pooled (D, gap) the stratified test IS the pooled exact test: **stratification does
not change the required n**; it makes the pooling legitimate (a prereg whose rows span languages is refused unless `strata: language`). The script
runs the frozen interleaved order through the exact DP under four stratum scenarios with the same pooled D and gap:

| scenario (skill vs superpowers, D=.30) | power 25/50/75/100 |
|---|---|
| homogeneous | 0.001/0.163/0.465/0.730 |
| D varies (code strata x1.25, text lower, pool mean .30) | 0.001/0.162/0.466/0.733 |
| effect only in code languages (same pooled gap) | 0.001/0.151/0.466/0.746 |
| mixed sign (code 2x the gap, text below zero) | 0.001/0.134/0.463/0.768 |

Heterogeneity moves power by a few points at most (heterogeneous gaps lower the variance of B - C, D - X_k^2 per pair), never the required n. For skill vs
bare +0.10 the same four give 0.380 / 0.382 / 0.385 / 0.387.

What stratification does change is the per-stratum reading. One language ALONE needs 112 pairs at gap .15 (784 over seven languages); the pool gives
python 37 (power 0.28 alone), go 16 and markdown 16 (0.055), sql 12 (0.02), yaml 8, rust 6, node 1 (about 0). Families are the same story (16 down
to 4 tasks, power <= 0.055). Per-language and per-family cells are DESCRIPTIVE; the decision is the pooled test.

## Recommendation
1. **Run skill vs superpowers first**, 2 arms, the frozen run order, looks at 25/50/75/96. It is the only comparison whose required n (112 at D=.30, 72 at
   D=.20) is near the pool and cap: worst case USD 59.52, expected about USD 46, USD 65 left under the cap. Its power in this pool is 0.72 at D=.30: say so.
2. **Do not preregister skill vs bare.** +0.10 needs 249 pairs (USD 154) and +0.05 needs 975 (USD 605); both exceed the cap and the pool. Report the bare
   arm descriptively only if it is run for free on the same tasks (it is not: it costs USD 29.76 more at 96).
3. If the first comparison stops for futility or ends FINAL, the remaining USD 65 does not buy a decision elsewhere; spend it on more fresh tasks
   (112 needed) rather than on a new comparison.
4. Stopping rule (frozen in the prereg): pairs enter as "<superpowers> <skill>"; at each look the two-sided exact p of (w, w+l) must be <= 0.0007 / 0.0075 /
   0.0225 / 0.0599; SUPPORTED iff the first efficacy stop has w > l; futility stop at 25 when w - l <= 0 and at 50 when w - l <= 1; FINAL = NOT SUPPORTED at 96.
   The CMH over language is printed beside the verdict and is not a second gate. Hard spend stop USD 62 for the run.

## Limits
Pairs are treated as independent (tasks of one family share difficulty; n=1 per cell adds run noise). The prereg's grader digests are taken from branch blobs and
omit `prod-implement/_lib/grade_build.py`, which two branches change to different bytes, and one `hidden/test_keyed.py` line (the pinned gitleaks flags its name plus digest as a key; the scanner is not relaxed); they are regenerated with `lib/prereg.py` after the merge and before the
first live call. The mixed-sign and effect-in-code scenarios are illustrations, not measurements.

## Reproduce
```
python3 -I -B benchmarks/eval/power_plan_p647.py            # the full report (about 30 s)
python3 -I -B benchmarks/eval/power_plan_p647.py --check    # invariants
python3 -I -B benchmarks/eval/power_plan_p647.py --recount  # needs the branch commits locally
```
