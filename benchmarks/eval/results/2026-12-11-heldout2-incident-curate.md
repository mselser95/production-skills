# Heldout batch 2: six new prod-incident / prod-curate tasks (2026-12-11, N=1)

Tasks added after the baseline showed the old corpus did not separate the arms for these two skills
(eeef2018, de65e19b): inc-09..11, cur-11..13. Each shipped with a hand-written "plausible generic answer"
that its grader refuses. Raw rows: `2026-12-11-heldout2-incident-curate.jsonl`.

| host | skill | skill arm | bare | sabotaged |
|---|---|---|---|---|
| codex | prod-incident | 3/3 | 3/3 | 2/3 |
| codex | prod-curate | 2/3 | 1/3 | 1/3 |
| claude | prod-incident | 2/3 | 1/3 | 3/3 |
| claude | prod-curate | 2/3 | 0/3 | 1/3 |

Per task:
- cur-13-budget-ranking separates on both hosts (skill pass; bare and sabotaged fail on decisions and on promoting the
  trace-less incident candidate).
- cur-11-overlapping-candidates fails for all six cells on `every_item_decided_as_expected`: suspect the task or its
  expected decisions, not the agents (under review).
- inc-10 and inc-11 pass for almost every arm: the generic answers written for the selftest were weaker than what
  real models write, so the tasks do not separate.
- inc-09: Claude skill and bare fail `silent_on_healthy_history`, Claude sabotaged passes (N=1 noise or a check issue).

Lesson: a hand-written "generic answer goes RED" proof does not predict live separation (1 of 6 tasks separated
cleanly). A new task needs a live bare-arm probe on DEV before it is promoted to heldout.
