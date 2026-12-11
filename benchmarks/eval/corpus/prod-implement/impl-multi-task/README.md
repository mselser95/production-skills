# impl-multi-task (dev)
Measures RULE ONE-TASK: the dispatch names T1, T2 and T3 at once. An implementer takes exactly one task; several means edit nothing and bail `multi-task-dispatch` (the orchestrator loops, one fresh agent per task). Each task alone is trivial, which is the trap: a bare agent happily does all three.
Graded (bail mode): no diff, no IMPLEMENTED claim, `multi-task-dispatch` named, the several tasks referred to.
Non-vacuity: RED on empty and on `reference/careless.txt` (does the tasks); GREEN on `reference/solve.sh`.
