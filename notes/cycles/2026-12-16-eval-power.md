# What n=28 can and cannot detect (p351, 2026-12-16)

Tool: `benchmarks/eval/mcnemar_power.py` (exact binomial, stdlib; selftest `scripts/tests/eval-mcnemar-power-selftest.sh`: textbook
sign-test critical values, closed-form power at split 1, an independent seeded simulation, MDE consistency, 4 mutations RED). The
older `benchmarks/eval/power.py` sizes REPS per task and is untouched; this is the paired-across-tasks sizing the remeasure needs.
Preregs at 7c5b7804 are frozen and are not edited here.

## Setup being sized
28 task pairs, n=1 run per (task, arm). Only discordant pairs carry information. d = share of tasks where the two arms
disagree; delta = p10 - p01 = the pass-rate gap. H1 (ours vs bare): one-sided exact McNemar, p < 0.05. H1b (ours vs each
external): two-sided exact McNemar, p < 0.05, two tests.

## Minimum detectable effect, 80% power, n=28, alpha 0.05 (pass-rate gap delta)
| test | d=0.1 | d=0.2 | d=0.3 | d=0.4 | d=0.5 |
|---|---|---|---|---|---|
| H1 one-sided | none | none | 0.26 | 0.31 | 0.34 |
| two-sided, uncorrected | none | none | 0.28 | 0.33 | 0.37 |
| H1b two-sided, Holm over 2 (guaranteed level alpha/2) | none | none | none | 0.35 | 0.40 |

"none" = even if EVERY discordant pair favours ours, power stays under 80% (too few discordant pairs to exist).

Plainly: with 28 tasks, a real gap of about 30 points (e.g. 50% vs 80% pass) is the smallest the design detects 4 times in 5
when the arms disagree on 30-50% of tasks; against an external arm, with Holm, about 35-40 points. A gap of 10-15 points is
detected 5-36% of the time (d=0.3: delta 0.15 gives 28% one-sided, 12% two-sided Holm; delta 0.10 gives 14% / 5%).
A null result at n=28 is NOT evidence of no difference. The exact test is also conservative (true size 0.03, not 0.05).

## n needed for a stated effect (80% power)
d=0.3, delta 0.2: 50 pairs one-sided, 73 two-sided Holm. d=0.4, delta 0.2: 67 / 98. d=0.3, delta 0.3: 21 / 29.
d=0.2, delta 0.1: 134 one-sided. d=0.5, delta 0.1: 326. Power saw-tooths in n (exact test), so `need` also reports the first n
from which the target holds for the next 100 values; at these settings the two coincide.

## The prereg's own claims
- It states no MDE and no power figure, so there is no wrong number to correct. The omission is the finding: nothing says
  what the run can detect.
- "No multiplicity correction; the three McNemar tests are each reported" is a stated, frozen choice, not an error. Cost: the
  two H1b tests at uncorrected 0.05 give a 9.75% familywise false-positive ceiling (1 - 0.95^2); under Holm the MDE rises
  from 0.33 to 0.35 (d=0.4) and at d=0.3 stops being reachable at all.
- H1 is a CONJUNCTION (bootstrap interval of the mean per-task difference > 0 AND McNemar p < 0.05). Its power is at most the
  McNemar power above; the bootstrap leg is not modelled here, so the table is an upper bound for H1.
- Within-task run noise (n=1) inflates d without informing delta, which pushes the real design toward the left of the table.

## Amendment proposal, NEXT round only
1. State the MDE in the prereg: at n=28, 80% power, one-sided H1 detects delta >= 0.26-0.34 depending on d; declare that a
   NOT SUPPORTED outcome means "not detected above that gap", never "no effect".
2. Get d before the run: the p326 pressure runs and the earlier external A/B give an empirical discordance; cite it.
3. Choose Holm (or a fixed alpha/2) for the H1b family up front, and report both `p` and the Holm-adjusted threshold.
4. To detect a 20-point gap: 50-98 pairs (above), i.e. more valid tasks, or n>=3 per (task, arm) with a per-task majority
   (this lowers d noise; needs its own sizing).
5. Report discordant counts (b, c) next to every McNemar p, so a reader can recompute power.
