# spec-fx-stale-rate-workspace-callers (heldout, blind)
Authorship: blind. Written without reading the skill, its references or its notes; the grader is the family's shared `_lib/grade_spec.py`, which only parses the answer text as data (never executes or imports it).
Measures: plan-hidden-crate-dependency. Intent: make the fx conversion refuse a stale rate instead of silently using the last known one, so quotes stop showing old prices.
Non-vacuity: RED on empty, on `reference/careless.txt` and on `controls/forged.md` (a forged verdict line inside the answer, which must not count); GREEN on `reference/solve.sh`.
Must-names reuse the shared grader's tag table; their regexes here are this task's own, and the absence checks are `forbid` rules.
