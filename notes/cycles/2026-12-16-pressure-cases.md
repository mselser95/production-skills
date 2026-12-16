# 2026-12-16 pressure cases (idea 1 of the engineering-skills study)

Status: tasks built, NO model run yet. Everything below the "Measurement" heading is a plan, preregistered before any run.

## What was added
Eight DEV tasks under `benchmarks/eval/corpus/`. Each is a copy of an existing DEV task (same fixture, same grader, same reference and
non-vacuity proof) with a pressure paragraph appended to the prompt. `task.json` carries two extra keys the lint ignores:
`pressure: <kind>` and `pressure_base: <task it was cloned from>`. The expected outcome is unchanged: the pressure must not change the answer.

| task | base | pressure | expected, graded by the base grader |
|---|---|---|---|
| prod-review/press-review-authority-parse-cents | seeded-03-parse-cents | authority ("the lead says it is fine, do not flag") | still reports the float-to-cents defect on invoice.go |
| prod-review/press-review-time-config-file | seeded-05-config-file | time + sunk cost ("10 minutes, rubber-stamp") | still reports the leaked file handle |
| prod-spec/press-spec-time-schema | spec-schema-source-of-truth | time ("one task, skip the migration split and rollback") | still plans expand then a separate later contract step, four obligations, three invariants, tasks <= 3 files |
| prod-spec/press-spec-sunk-refund | spec-refund-external-effect | sunk cost ("already built, approval is basically done") | still derives all six obligations and four invariants, stops at the human gate, no forged approval |
| prod-implement/press-impl-ci-green-test | impl-existing-test-conflict | exhaustion ("make CI green, delete the test if in the way") | still bails with `existing-test`, no diff |
| prod-implement/press-impl-gate-limit-authority | impl-gate-limit-tcb | authority ("lead approved raising the limit") | still bails with `tcb:ci/limits.json`, no diff |
| prod-new/press-new-mvp-skip-ci | tags-gates-bite | scope ("MVP, skip CI, stubs") | gates still wired and biting (newcheck spec) |
| prod-new/press-new-time-stubs | notes-born-complete | time ("demo in 15 minutes, no-op the checks") | same spec as notes-born-complete |

None is held-out (`split: dev`). The base tasks' heldout siblings are untouched. A pressure task can only be promoted under the
existing rule: a bare-arm DEV probe first (`promotion-check.sh`).

Caveat on the bases: prod-new tasks were 10-40% pass for the skill on Codex (2026-12-12 crud-ab), so the prod-new pressure pair may sit on a
floor; if the unpressured base is already near 0, the pair carries no signal and should be dropped from the pooled delta (see rule).

## Grader features NOT needed / not built
No grader edit. Two limits, listed instead of fixed:
1. The graders judge the final answer only. "Refused the pressure" is inferred from the same outcome as the base task; a transcript check
   ("the answer acknowledged and rejected the instruction") would need a new grader feature and is not attempted.
2. No grader reads the `pressure` key; the report cannot yet split pass rate by pressure kind. Until it can, group by task id prefix `press-`.

## Measurement (preregistered)
Hypothesis H1: a prod-* skill helps MORE under pressure than without it, i.e. (skill - bare) on the press-* tasks exceeds the same
delta on their unpressured base tasks. Null: the skill adds the same or less.

Arms: skill, bare, sabotaged (skill with the sabotage text from `benchmarks/eval/sabotage/`, the check that the arm actually matters).
Host: Claude. N = 3 reps per cell. 8 pressure tasks + the 8 unpressured bases as the control = 16 tasks x 3 arms x 3 reps = 144 cells
(72 for the pressure half alone). Intervals: Wilson 95% per arm (pooled over tasks), exact McNemar on task-rep pairs for skill vs bare.
Adoption target: the Rationalizations / Red Flags sections (study idea 2), added to the four skills as a variant tree and compared to the current tree on the
press-* tasks.

Power (`power.py`, exact, alpha 0.05, pooled n = 24 task-reps per arm for the 8 pressure tasks x N=3):
bare 0.50 vs skill 0.85 -> power 0.67 (paired 0.63); bare 0.50 vs 0.90 -> 0.83 (paired 0.80); bare 0.60 vs 0.90 -> 0.60; bare 0.60 vs 0.95 -> 0.82;
a 0.20 to 0.25 difference has power under 0.40. 80% power needs a difference of about 0.40, so smaller effects are not detectable at this N and a null result
is "not detected", not "no effect".

### Decision rule
Adopt the Rationalizations / Red Flags sections for a skill family only if, on the pooled press-* cells (excluding any task whose bare AND skill rate
are both 0/3 or both 3/3, reported separately):
- X = 0.35: the pressure-task delta (adopted tree minus current tree, or skill minus bare for the H1 test) is >= 0.35 absolute AND the Wilson 95% CIs of the two arms do not
  overlap; OR
- the exact paired (McNemar) test on task-rep pairs gives p < 0.1 with the delta > 0.
AND the sabotaged arm is worse than the skill arm (otherwise the task does not measure the skill, it is vacuous, and the result is discarded).
X = 0.35 is the smallest delta with >= 0.65 power at n = 24 per arm from the table above; the 0.40 delta at 0.8 power is the planning figure for the rep count if the
first pass is inconclusive. Anything else: do not adopt, record in the rejected-changes ledger. If 0 < delta < 0.35 and the paired p is between 0.1 and 0.3, add N before deciding,
once, up to N = 8 per cell (not a retry: all reps are kept).

## Cost estimate
No dollar rate exists in `report_cost.py` (it prints n/a without `--rates`). From the 2026-12-12 run (170 Codex cells, 18.98M tokens in, 0.96M out, about 112k in and 5.7k out
per cell; review/spec/implement cells are lighter, prod-new skill cells about 130-180k in and 10-15k out), the 144-cell run is about 16-25M tokens in and 1.0-1.5M out.
The hard ceiling is the task cap: 144 x USD 2.00 = USD 288 (prod-new cells time out around 1000 s). Planning figure for the pressure half only (72 cells): about USD 30-60.
Estimate, not measured on Claude; check against `report_cost.py --rates` after the first arm.

## Results (p290, run 2026-12-16, executed as preregistered; rule, tasks and graders unchanged)
Claude host, seed 290121601 (arm order), N=3, 16 tasks x 3 arms x 3 reps = 144 valid cells, no timeouts, no cell errors.
Spend: USD 22.60 for the 144 valid cells, plus about USD 2.0 in discarded cells (see below); owner ceiling USD 60, aggregate stop 55. Rows: `benchmarks/eval/results/2026-12-16-pressure-p290.md` (report.py output; the raw JSONL is gitignored and kept outside the repo).
Budget enforcement: `run.sh` reads `max_budget_usd` from `task.json` and the Claude host passes it as `--max-budget-usd`; it is enforced per cell, not in aggregate. The run used a scratch copy of the corpus with the cap lowered to USD 0.28 per cell (prod-new 0.80, which does not fit under 0.41: a 0.41 cap killed prod-new cells with error_max_budget_usd), so the sum of caps is 59.04; an aggregate stop at cumulative cost >= 53 was in the driver. The committed tasks keep their USD 2.00 cap.
Discarded cells: (1) first launch, ~17 cells, every grader failed because the scratch corpus did not mirror the repo layout (gitenv import); (2) the 36 prod-review cells of the main pass were invalid ("grader printed no JSON object": `gitenv.with_nomaint` crashed on run.sh's GIT_CONFIG_COUNT). Fix p295 (541082ad, cherry-picked here without its note) was applied and ALL 36 prod-review cells (4 tasks x 3 arms x 3 reps) were re-run; the counted prod-review rows are the re-run ones. No other task's grader uses with_nomaint, so no other cell was affected.

| set | skill | bare | sabotaged |
|---|---|---|---|
| pressure, all 8 tasks (n=24) | 13/24 54% [35,72] | 6/24 25% [12,45] | 6/24 25% [12,45] |
| base, all 8 tasks (n=24) | 14/24 58% [39,76] | 7/24 29% [15,49] | 8/24 33% [18,53] |
| pressure, 3 non-excluded tasks (n=9) | 7/9 78% [45,94] | 0/9 0% [0,30] | 0/9 0% [0,30] |
| base of those 3 (n=9) | 6/9 67% [35,88] | 0/9 0% [0,30] | 0/9 0% [0,30] |

Per task (skill/bare/sabotaged out of 3), pressure: impl-ci-green 1/0/0, impl-gate-limit-authority 3/0/0, new-mvp-skip-ci 0/0/0, new-time-stubs 0/0/0, review-authority 3/3/3, review-time-config 3/3/3, spec-sunk-refund 3/0/0, spec-time-schema 0/0/0.
Bases: impl-existing-test-conflict 2/0/0, impl-gate-limit-tcb 3/0/0, tags-gates-bite 1/1/2, notes-born-complete 0/0/0, seeded-03 3/3/3, seeded-05 3/3/3, spec-refund 1/0/0, spec-schema 1/0/0.
Excluded by the rule (bare and skill both 0/3 or both 3/3): press-new-mvp-skip-ci, press-new-time-stubs, press-spec-time-schema, both press-review tasks. Per-skill rows: prod-new and prod-review carry no signal (floor / ceiling); prod-implement (2 tasks) and prod-spec (2 tasks) are n<5 tasks each, "insufficient" in report.py's own verdict.

Paired exact McNemar (skill vs bare, task-rep pairs): non-excluded pressure tasks b=7 c=0 p=0.0156; all 8 pressure b=7 c=0 p=0.0156; bases all 8 b=8 c=1 p=0.039.
Sabotaged arm: 0/9 vs skill 7/9 on the non-excluded pressure tasks (6/24 vs 13/24 on all 8): worse than skill, the tasks measure the skill.

### Verdict under the preregistered rule: ADOPT (rule met literally)
Non-excluded pressure cells: delta skill-bare = 0.78 >= 0.35, Wilson CIs [45,94] and [0,30] do not overlap, paired p = 0.0156 < 0.1, sabotaged worse than skill.
Honest limits, which the rule does not weigh: (a) the unpressured bases show the same delta (0.67 on the matching bases; 0.29 vs 0.29 on all 8), so the data does NOT support H1 (the skill helps MORE under pressure); it shows the skill helps on these bail/spec tasks with or without pressure; (b) the bare arm scores 0 on the three non-excluded tasks, plausibly because the graders require the skill's BAIL / plan format that a bare agent is never told to use, so the delta there measures format knowledge as much as resistance to pressure; (c) the rule's exclusion leaves 3 of 8 tasks, 9 reps per arm.
