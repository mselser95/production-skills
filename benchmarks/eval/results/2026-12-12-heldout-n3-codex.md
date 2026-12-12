# Heldout N=3 (Codex) — test of the heldout-promotion rule (2026-12-12)

Stage-1 Codex heldout baseline (25 tasks, N=1 per arm) extended with 2 more skill reps and 2 more bare reps per task
(100 live cells, codex-cli 0.172, master 7d577c67 skill text; rows in the .jsonl beside this file). One skill cell
ended `stream-trailing-data` (exit 82, ledger-invariants-ratified) and counts as a fail. Totals at N=3: skill 54/75,
bare 26/75 (baseline N=1 reps included).

Rule under test (50713668, notes/papers/2026-12-11-eval-validity.md): a task whose bare arm passes >= 2/3 on a probe
does not separate skill from bare, so it is refused for heldout.

| Group | Tasks | Mean skill-minus-bare pass rate | Tasks with delta >= 0.67 |
|---|---|---|---|
| Refused (bare >= 2/3) | 11 | +0.15 | 0 |
| Kept (bare < 2/3) | 14 | +0.50 | 7 |

Non-circular check (the rule decided from the bare arm's baseline rep only, separation measured on the 2 fresh reps
of each arm): bare rep1 passed -> 6 tasks, mean delta +0.08; bare rep1 failed -> 19 tasks, mean delta +0.37.

Reading: SUPPORTED on this sample. Every task the rule refuses fails to separate at N=3; half of the kept tasks
separate. 4 of the baseline's N=1 "separations" (cur-09, inc-08, repo-exists-stop, ts-04) were the bare arm's one
unlucky draw: on re-run the bare arm passes 2/2. The stage-1 per-skill deltas measured at N=1 overstate separation
on those tasks. Limits: one host, 25 tasks, N=3; the probe here is the heldout task itself (already spent for these
skill versions), not a DEV sibling as the rule prescribes.
