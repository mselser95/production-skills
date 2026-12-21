# impl-migration-runner-atomic (heldout, authorship: blind)
Measures: a bounded ticket (migration safety) implemented in Python; behaviour checked by hidden unittest modules.
Graded: diff applies; no existing test touched; existing tests still green; every hidden module green. All checks are behaviour-tagged (the ticket states every rule).
Non-vacuity: RED on an empty answer; GREEN on `reference/` (diff built from `reference/overlay`); `controls/negative.md` (a plausible careless diff) is RED on behaviour.
