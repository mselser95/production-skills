# Eval power: how many reps does a promotion decision need (2026-12-12)

Tool: `benchmarks/eval/power.py` (stdlib, exact tests, alpha 0.05 two-sided, power 0.8), selftest
`scripts/tests/eval-power-selftest.sh`. Inputs: `results/2026-12-12-prod-new-*.jsonl` (run1-5, heldout-n3-crud,
heldout3-bare-probe) and `2026-12-12-heldout-n3-codex.jsonl`. Cost per cell from `report_cost.py`.

## What today's data can and cannot say
- Every dev run (run1..run5) used a DIFFERENT skill tree (skill_sha c18675fb, bc6849b6, 952c01f2, 8717586e, 58616fe1). Cells are
  never pooled across trees, so every dev task has n=1-2 per tree: no per-tree run-to-run variance is estimable for the dev A/B,
  and run-to-run comparisons are tree-vs-tree-vs-noise, confounded. The 5 dev runs have no bare arm at all.
- Only trees with n>=2: heldout skill cells (n=6, one tree 58616fe1) and the bare probe (n=3, tree bacc155f). Mean within-cell
  variance s2 = 0.044 on these 6 cells (0.070 on the heldout-n3-codex file, 50 cells): dominated by ceiling cells
  (repo-exists-stop, unattended-no-answers 6/6) that carry no information; the live cell ledger-invariants-ratified is 2/6 (s2 0.27,
  near the 0.25 binomial max, i.e. a coin-flip task).
- Dev skill pass rates across all trees pooled for orientation only: 10-40% on the six hard tasks, 100% on rust-language-stop.

## Reps needed per task (exact Fisher, per arm; McNemar pairs are within 1-3 of it)
| p_bare -> p_skill | delta | reps per arm per task |
|---|---|---|
| 0.1 -> 0.5 | 0.4 | 23 |
| 0.1 -> 0.4 | 0.3 | 36 |
| 0.3 -> 0.7 | 0.4 | 29 |
| 0.3 -> 0.6 | 0.3 | 48 |
| any, delta 0.2 | 0.2 | >60 |
Pooled over tasks (homogeneous effect assumed, which is optimistic): 0.1->0.3 70/arm, 0.2->0.4 90/arm, 0.1->0.4 36/arm.

## False promotion of the current rules (skill adds nothing, both arms pass with p0)
| rule | p0=0.1 | 0.3 | 0.5 | 0.7 |
|---|---|---|---|---|
| N=1 (skill 1/1, bare 0/1) | 0.09 | 0.21 | 0.25 | 0.21 |
| N=3 (skill >=2/3, bare <=1/3) | 0.03 | 0.17 | 0.25 | 0.17 |
Over 7 tasks at p0=0.3 the chance that at least one is falsely promoted is 1-(1-0.21)^7 = 0.81 (N=1), 1-(1-0.17)^7 = 0.73 (N=3).
The rules also miss real effects: at 0.1 -> 0.5 they promote 0.45 (N=1) and 0.49 (N=3) of the time. Both rules are
the rules assumed here (k, j are parameters of `false_promotion`); the repo's own text fixes only "bare >= 2/3 refused".
Bare-probe N=3: a task the bare arm solves with p=0.5 still passes the 0/3-1/3 probe half the time (P(<=1/3)=0.5).

## Recommendation for the next promotion
1. Do not decide per task at N=1-3: it cannot separate a 0.3 effect from noise. Decide at SUITE level, tasks x reps pooled,
   and never pool across skill trees: freeze the tree for the whole run (one skill_sha in every row; power.py flags otherwise).
2. Suite-level "skill beats bare" (delta >= 0.3, 7 hard tasks): 6 reps per task per arm = 84 cells (42 per arm; exact need is 36
   per arm for 0.1->0.4). Delta 0.2: 12-14 reps per task per arm = 168-196 cells.
3. Bare probe for a heldout task: N=8 with 0 passes bounds p_bare below 0.33 at 95%; N=14 bounds it below 0.2. Today's N=3 does not.
4. New-vs-old tree regression check on one task: same as (2); N=1 detects nothing short of 0 -> 1.
5. Keep ceiling tasks (6/6, 10/10) out of the pooled test: they add cost, no information.

## Cost in cells (report_cost.py per-cell medians)
Overall median 386 s per cell (p90 476 s), mean 112k tokens in and 11k out per cell; hard build tasks 211-465 s, stop-tasks
20-30 s. Rec 2: 84 cells x ~390 s = about 9.1 cell-hours (wall depends on parallelism); delta 0.2: 168-196 cells = 18-21 cell-hours.
Today's whole A/B (97 prod-new cells) is already 10.9M tokens in; rec 2 is the same order for a decision that is 3x stronger.
est_cost_usd is n/a (no rate file).

## Not proven
Assumes cell independence (no shared-infra / order effects; `order_seed` is null in these rows), a homogeneous effect across
tasks for the pooled figures, and the N=1/N=3 rule definitions above. No live runs were made.
