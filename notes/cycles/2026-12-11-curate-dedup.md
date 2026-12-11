# Cycle 2026-12-11: prod-curate candidate-vs-candidate dedup

Evidence: heldout cur-11-overlapping-candidates failed all six live cells (codex and claude, skill/bare/sabotaged).
Every cell rejected c_min_b as a duplicate of c_min_a. Both kill mut-no-minimum, which the blocking lane misses,
so both should promote. SKILL.md step 3 already said dedup is against "the blocking lane alone", yet skill-arm
agents still deduplicated candidates against each other. Codex bare/sabotaged were also pulled by the config
budget (PROD_RATIFY_BUDGET_PER_WEEK), which belongs to the ratification queue, not the promotion batch.

Hypothesis: the rule is present but not salient. Agents carry the prior "two tests killing the same mutant are
redundant", and a one-clause scope note does not beat it.

Change: prod-curate/SKILL.md step 3 now states, where the dedup runs, that the comparison is against the blocking
lane only, that two candidates killing the same blocking-missed mutant are both promoted, that the opposite
instinct is wrong here, and that the weekly budget caps ratification, never this batch's decisions. +5 lines,
skill-weight ok (prod-curate eager ~6553 tok).

New DEV task: cur-14-shared-mutant-trio (backoff/duration domain). c_cap_a and c_cap_b both kill mut-no-cap
(missed by blocking), c_minutes kills mut-minutes-as-seconds; all three promote although the budget is 1;
d_growth_dup only kills mut-linear, already killed by blocking, so it is rejected. Selftest: reference passes,
unsolved fails (lint), generic "reject c_cap_b as duplicate" is RED, generic "trim to the budget" is RED.

Not proven: no live model run. The orchestrator runs the paired A/B (old vs new skill text) on the dev tasks.
