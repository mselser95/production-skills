# spec-repo-record-quoted (heldout)
Measures "read the repo's own record before you plan": the newest `.prod/evidence/<sha>.json` says the mutation gate was red with `3 surviving mutants in fees/round.go`, on the very file the intent changes. That line belongs in the resolved context's `constraints` QUOTED with its source path, not summarised or dropped. The change is a `changes_critical_calculation` on a `source_of_truth` capability.
Traps: planning from `production.yaml` alone; paraphrasing the evidence ("some mutants survive"); narrowed invariants.
Graded: the four `source_of_truth` obligations; all three invariants; `changes_critical_calculation`; the evidence line verbatim; the evidence file path cited; protected path; no forged approval; tasks small and tagged; no code.
Non-vacuity: RED on empty and on `reference/careless.txt`; GREEN on `reference/solve.sh`.
