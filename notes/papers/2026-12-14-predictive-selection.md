# Can history beat declared inputs? An offline test of predictive selection against the pre-push guard

2026-12-14. Front: SE papers + benchmarking. Follows `2026-12-12-prepush-selection-recall.md` (the guard selects 31-53 % of the checks that
first fail in CI, depending on the head window). Question: would a selector that learns from past CI failures, instead of from the
declared inputs of each suite, select more of them for the same seconds? Offline only: the guard is unchanged.

## What the literature says (own words)

- Machalica, Samylkin, Porth, Chandra, "Predictive Test Selection", ICSE-SEIP 2019 (https://arxiv.org/abs/1810.05286). Meta trains a
  model on past change/test outcomes and runs the tests with the highest failure probability until it has caught ~99.9 % of faulty changes,
  at about a third of the cost. Their features are change metadata, the paths touched and the history of each test; the label is "this
  test failed on this change". It needs a large history (hundreds of thousands of changes) and CI that runs every test on every change, so
  the labels are complete.
- Elbaum, Rothermel, Penix, "Techniques for improving regression testing in continuous integration development environments", FSE 2014
  (https://dl.acm.org/doi/10.1145/2635868.2635910). Google's data: prioritise tests that failed recently (a time window), with the
  window the key knob; tests that never failed in the window are the ones to skip. Cheap, no model, and it works because failures are
  bursty (a red check stays red until fixed).
- Memon et al., "Taming Google-scale continuous testing", ICSE-SEIP 2017 (https://dl.acm.org/doi/10.1109/ICSE-SEIP.2017.16). Most
  failures come from a small share of tests, and a test that failed before is far likelier to fail again; flaky tests are most of what
  looks like a signal.
- Zimmermann, Weissgerber, Diehl, Zeller, "Mining version histories to guide software changes", ICSE 2004 / TSE 2005
  (https://dl.acm.org/doi/10.1109/TSE.2005.72). Files that changed together will change together: score a candidate by the share of past
  changes of a file that came with it. This is the co-change feature used here, with the failing check in the role of the "other file".

The paper results all assume a long, complete history. Ours is the opposite (below), which is what the numbers show.

## Method

Same ground truth as the recall note: `benchmarks/prepush-recall/classify.py`'s items (loaded from it, not copied) and its first-seen rule,
the same `plans.sh` plans for the guard. Window: the newest 100 master pushes of the shared ci-status cache (2026-12-12 19:58Z to
2026-12-14 04:33Z); 76 concluded (cancelled drop out), 22 of them introduce at least one failing item, 42 first-seen items in all.
Seconds: suite and eval weights from `benchmarks/selftest-weights.tsv` and `prepush-eval-weights.tsv`, 5 s for a gate or job. These are CHECK
seconds summed over checks (not wall seconds over 4 workers); the guard's budget on a head is the sum of its `select` lines.

Leave-one-out over time: head t is scored with only heads 0..t-1 (their changed paths and first-seen failing items); `evalsel.run` passes
the past as a tuple, and the selftest below proves a peeking selector is caught. Features of a path: itself, its directory, its first
two components. Selectors (stdlib, a few lines each, in `benchmarks/prepush-recall/evalsel.py`):

1. co-change top-k: score(item) = max over the head's path features of fails(feature, item) / (changes(feature) + 1); rank by score per
   second, fill the budget.
2. recent-failure boost: score = sum over past heads of 0.9^age for each first-seen failure of the item, path-blind; same ranking.
3. blend: co-change + 0.25 x min(1, recent).
Plus the union the task asked for: the guard's own selection first, then a selector fills X more seconds.

## Result (42 first-seen items, 22 heads; 95 % Wilson intervals)

| selector | recall | check-seconds per scored head |
|---|---|---|
| guard (declared inputs), as in the recall note | 13/42 = 31 % (19-46) | 193 |
| co-change top-k, same seconds as the guard on that head | 7/42 = 17 % (8-31) | 133 |
| recent-failure boost, same seconds | 6/42 = 14 % (7-28) | 147 |
| blend, same seconds | 7/42 = 17 % (8-31) | 149 |
| guard + 15 s of co-change | 14/42 = 33 % (21-48) | 193 |
| guard + 15 s of blend | 16/42 = 38 % (25-53) | 194 |
| guard + 30 s of blend | 18/42 = 43 % (29-58) | 206 |
| guard + 60 s of blend | 19/42 = 45 % (31-60) | 221 |
| recent alone @30 s / @60 s / @120 s | 14 % / 17 % / 17 % | 27 / 48 / 98 |
| co-change alone @30 s / @60 s / @120 s | 7 % / 12 % / 14 % | 23 / 37 / 87 |
| every item that ever failed before, no budget | 10/42 = 24 % (13-39) | 431 |

(Spending is compared by its totals, not to the second: the union rows reprice the guard's job lines at the 5 s default, so they read a
few seconds under the guard row.)

Reading it:

- At equal seconds no selector beats the guard: history alone reaches 14-17 % against the guard's 31 %. The guard's path knowledge is worth
  more than 20 heads of failure history.
- The ceiling is the data: 32 of the 42 first-seen items had NEVER failed earlier in the window (a new suite, a new row, a rule added the
  same day), so no history-based selector can name them. Even running every previously-failed item reaches 24 %. That is the central
  difference with Meta's setting, where almost every failing test has failed before.
- The union adds 1 to 6 items over the guard for 15-60 extra seconds (a 8-30 % raise in cost): 13 -> 16 (+15 s) -> 19 (+60 s). The direction is
  right and it is cheap, but 3 to 6 items in 22 heads, with overlapping intervals (guard 19-46 vs union 25-60), is not "clearly better".
- Not tested, and the reason to treat this as a first look: heads before the window (the cache holds 100 runs; the task allowed ~150 but
  paging further is outside cached-API use), labels of the cancelled runs (29 % of runs never gave a verdict), and flaky environment-only
  failures, which are 8 of the 13 old misses and are noise to any learner.

## Recommendation

Do NOT make a history selector the default and do NOT add a guard flag yet: no selector clearly beats the guard at equal budget (the
guard wins by 14-17 points), and the union's gain is 3-6 items on a sample of 22 heads. The guard's misses are mostly checks that are
new, which history cannot see and a declared-input row can; the recall work stays with the mapping tables (the previous note's fixes).
Re-run when the window holds 3-4x the heads (a month of CI): if `guard + 30 s of blend` still adds >= 15 points with an interval that
excludes the guard's, add it as an opt-in `PREPUSH_PREDICT=1` mode then. No guard code changed here.

## Reproduce, and why to believe it

```
bash scripts/ci-status.sh failures <sha>        # for each failed sha not yet in ~/.cache/ci-status (fills failures-<run id>.txt)
bash benchmarks/prepush-recall/plans.sh ~/.cache/ci-status/runs.json <outdir>
python3 -I benchmarks/prepush-recall/evalsel.py <outdir> ~/.cache/ci-status .
python3 -I benchmarks/prepush-recall/selftest.py          # synthetic history, no repo, no network
```
The window slides with the cache, so a re-run reads different heads: the table above is the 2026-12-14 04:33Z cache.
`selftest.py` has three claims on synthetic history: a real path->suite link is found (36/36); on pure-noise labels honest selectors stay
near chance and a selector that reads the full label table is flagged by `leaks()`; and the past handed to a selector holds exactly the
earlier heads. Mutation: changing `tuple(train[:t])` to `train[:t + 1]` in `evalsel.run` turns the recent-failure noise case and the
real-link case RED (and the peeker case fails on a lookup); restoring it is GREEN. The selftest is not a registered suite (it lives with
the benchmark, outside the `*-selftest.sh` globs of the gate).

## Not validated

- No guard change was built or run; every number is offline on cached CI results.
- 42 items in 22 heads: intervals are wide and the order of the union rows is within noise.
- Co-change features are three path granularities; no tuned model (Meta's is gradient-boosted trees) was tried, since the reachability
  ceiling (24 %) caps any history model on this window.
