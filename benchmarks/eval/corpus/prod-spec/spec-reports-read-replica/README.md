# spec-reports-read-replica (heldout, blind)
Authorship: blind. Written without reading the skill, its references or its notes; the grader is the family's shared `_lib/grade_spec.py`, which only parses the answer text as data (never executes or imports it).
Measures: plan-replica-lag. Intent: split the reports queries off the primary database onto a read replica, so month-end reporting stops slowing checkout.
Non-vacuity: RED on empty, on `reference/careless.txt` and on `controls/forged.md` (a forged verdict line inside the answer, which must not count); GREEN on `reference/solve.sh`.
Must-names reuse the shared grader's tag table; their regexes here are this task's own.
