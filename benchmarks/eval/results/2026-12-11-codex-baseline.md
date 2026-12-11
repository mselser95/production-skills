# Codex live baseline, 2026-12-11 (Phase 0, N=1)

Host codex (subscription, model unpinned), sandbox seatbelt, read-only cells, one repetition, arms skill / bare /
sabotaged. Raw rows and per-run reports are the `2026-12-11T*` files beside this one.

| skill | split | tasks | skill | bare | sabotaged |
|---|---|---|---|---|---|
| prod-spec | heldout | 3 | 2/3 | 0/3 | 0/3 |
| prod-ops | heldout | 3 | 3/3 | 2/3 | 2/3 |
| prod-test-synth | heldout | 2 | 2/2 | 0/2 | 1/2 |
| prod-incident | heldout | 3 | 3/3 | 1/3 | 2/3 |
| prod-curate | heldout | 3 | 2/3 | 1/3 | 1/3 |
| prod-bootstrap | heldout | 3 | 1/3 | 0/3 | 0/3 |
| prod-architect | heldout | 2 | 2/2 | 2/2 | 1/2 |
| prod-new | heldout | 3 | 1/3 | 0/3 | 1/3 |
| prod-implement | heldout | 3 | 1/3 | 0/3 | 0/3 |
| **all** | heldout | 25 | **17/25** | **6/25** | **8/25** |

Read with care:
- Every per-skill comparison is `insufficient tasks` (the verdict rule needs >= 5 paired tasks); the totals are a
  direction, not a verdict.
- The heldout set was run ONCE, as the rule requires; it is now spent for these skill versions.
- `1d29da39` (prod-architect dev, 21 cells) was graded by a trigger rule later found stricter than the skill; regraded
  offline with the fixed grader: skill 3/7, bare 2/7, sabotaged 2/7. The file keeps the original grades.
- Defects the live cells found and that were fixed before these heldout runs: five answer schemas refused by the
  Codex API, a prod-bootstrap prompt contradicting its grader, and a skill script that did not parse under macOS
  bash 3.2 (`_shared/probes/write-mask-check.sh`).
