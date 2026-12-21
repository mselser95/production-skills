# Sequential (group-sequential) McNemar for the paired skill A/B eval (p351 + p378, 2026-12-17)

Tool: `benchmarks/eval/sequential_mcnemar.py` (stdlib, exact DP, no Monte Carlo). Selftest: `scripts/tests/sequential-mcnemar-selftest.sh`.
Design source: the p378 research note (looks 25/50/75/100, two-sided exact sign test on the discordant pairs, efficacy bounds
.0007/.0075/.0225/.0599, non-binding futility at n=25 (w-l <= 0) and n=50 (w-l <= 1)). The prereg block is in `benchmarks/eval/README.md`.

**Correction (p555, 2026-12-21).** The looks (25/50/75/100) count TOTAL completed pairs, ties included; the exact test itself uses only the discordant ones (`sequential_mcnemar.py` line 18 and `look_decision`, lines 59-61). STATE.md said the looks count discordant pairs: that was wrong. So the n you reach a look at is the run's pair count, and the test at that look sees w+l <= n.

## UNVERIFIED CITATIONS (read this first)
O'Brien-Fleming (Biometrics 35:549, 1979), Pocock (Biometrika 64:191, 1977) and Lan-DeMets (Biometrika 70:659, 1983) are cited FROM MEMORY.
Nobody fetched or read them: they are pre-arXiv. Nothing in the code depends on them (the bounds are used as given and checked by exact
enumeration, not derived from those papers), but the words "OBF-shaped" and "Lan-DeMets spending" are unverified labels. Verify the
citations before quoting them anywhere. The arXiv sources of the p378 note (Johari et al. 1512.04922, Grunwald et al. 1906.07801, Miller
2411.00640) were fetched by the research agent; this change did not re-read them.

## What `--design` recomputes (exact DP over (w, l), q = discordance rate, H1 = 20-point gap)
| q | type-I (rule) | type-I (futility ignored) | E[n] H0 | power H1 | E[n] H1 |
|---|---|---|---|---|---|
| 0.2 | 0.0173 | 0.0397 | 47.1 | | |
| 0.3 | 0.0191 | 0.0433 | 48.7 | 0.9390 | 66.8 |
| 0.4 | 0.0212 | 0.0481 | 49.7 | 0.8552 | 72.0 |
| 0.5 | 0.0221 | 0.0498 | 50.3 | 0.7690 | 74.4 |
| 0.6 | 0.0221 | 0.0494 | 50.8 | | |

Reproduces the note: alpha <= 0.05, E[n|H0] 49.7 (~50), power 0.855 and E[n] 72.0 at q=.4; power .939/.769 and E[n] 66.8/74.4 at q=.3/.5.
The note's boundary table was also recomputed independently (exact rationals) and matches in all 22 cells.

## Discrepancies, not tuned away
1. The note puts the worst type-I at 0.0494 at q=0.6. The DP puts it at 0.0498 at q=0.5 (0.0494 at q=0.6). Both are below 0.05; the margin at the worst q is 0.0002, i.e. the last bound has essentially no slack, and the bounds were calibrated on a grid, not on every q. The a_k were not changed.
2. "type-I <= 0.05" is only true as a GUARANTEE for the efficacy bounds with futility ignored (0.0498 worst). With the futility rule applied the rate is about 0.022 (futility also stops A>B paths). The selftest checks the futility-ignored number, because futility is non-binding by design.
3. q beyond 0.6 (the note itself flags 0.9) is not checked.

## Mutations (selftest)
Loosening the last bound to 0.08 turns the type-I check RED. Dropping the futility rule turns the E[n|H0] check RED (~50 rises to ~100). Weakening the look-2 threshold, a one-sided p, and removing FINAL are also RED.
