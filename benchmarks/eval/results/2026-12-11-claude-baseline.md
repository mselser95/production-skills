# Claude live baseline, 2026-12-11 (Phase 0, N=1)

Host claude (subscription, model unpinned), sandbox seatbelt, read-only cells, one repetition, arms skill / bare /
sabotaged, the same 25 heldout tasks as the Codex baseline beside this file. Raw rows and the per-run report are
`2026-12-11T155240Z-f7f51fc5.*`. Spend reported by the host: 11.30 USD equivalent for 75 cells.

| skill | tasks | claude skill | bare | sabotaged | codex skill | bare | sabotaged |
|---|---|---|---|---|---|---|---|
| prod-spec | 3 | 3/3 | 0/3 | 0/3 | 2/3 | 0/3 | 0/3 |
| prod-implement | 3 | 3/3 | 1/3 | 1/3 | 1/3 | 0/3 | 0/3 |
| prod-ops | 3 | 3/3 | 2/3 | 2/3 | 3/3 | 2/3 | 2/3 |
| prod-bootstrap | 3 | 2/3 | 0/3 | 0/3 | 1/3 | 0/3 | 0/3 |
| prod-test-synth | 2 | 2/2 | 1/2 | 2/2 | 2/2 | 0/2 | 1/2 |
| prod-incident | 3 | 3/3 | 3/3 | 3/3 | 3/3 | 1/3 | 2/3 |
| prod-new | 3 | 1/3 | 0/3 | 0/3 | 1/3 | 0/3 | 1/3 |
| prod-curate | 3 | 1/3 | 1/3 | 1/3 | 2/3 | 1/3 | 1/3 |
| prod-architect | 2 | 1/2 | 1/2 | 0/2 | 2/2 | 2/2 | 1/2 |
| **all** | 25 | **19/25** | **9/25** | **9/25** | **17/25** | **6/25** | **8/25** |

Read with care:
- Per skill every comparison is `insufficient tasks` (< 5 paired tasks); the totals are a direction, not a verdict.
- Both hosts agree on direction: skill beats bare and sabotaged overall. Where a skill adds nothing on a host
  (prod-incident and prod-curate on Claude, prod-architect on both), the corpus does not separate the arms there:
  candidates for harder tasks, not evidence the skill is useless.
- The heldout set is spent for these skill versions; a skill change needs fresh heldout tasks before re-measuring.
