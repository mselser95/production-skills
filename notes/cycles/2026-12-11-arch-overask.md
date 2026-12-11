# Cycle: prod-architect over-asks when the intake already decides (H1)

## Hypothesis
The skill pushes the model to ask where the bare arm decides. Cause: the skill treats "unknown" as "ask", with no
exception for a case where the numbers that decide the choice are already in the intake.

## Evidence
Live Codex batch 2026-12-11T134659Z-1d29da39, dev tasks. Skill arm set `needs_more_info: true` on arch-01, arch-02
and arch-05. Bare decided on 02 and 05 and asked once on 01 (one
vendor-dedup question). The skill's questions were not about missing deciding numbers:
- arch-01 (1.2M jobs/day, 5x peak, 3 engineers, all stated): asked about provider dedup, same-transaction insert,
  headroom and failover tolerances.
- arch-02 (4,000 writes/s sustained, 85% CPU, no-loss durability stated): asked for peak ingest rate, latency targets and failure scope.
- arch-05 (60k MAU, 25 req/day, 4 engineers, 99.9%, p99 500 ms all stated): asked for recovery time, peak rate, staleness.
The only tasks whose right answer is to ask are arch-04 (heldout) and arch-09 (conflicting rate); heldout showed no skill gain.

## Diagnosis (what drives it)
- `prod-architect/SKILL.md:34-38` (step 1): "Ask the human in one batch"; rows that can change an irreversible choice
  "are asked twice, once now and once at step 5". Nothing says to stop asking when the number is already stated.
- `prod-architect/SKILL.md:87-91` (step 5): "Stop and get an explicit answer ... on the data model, the consistency model,
  tenancy ... A silent default on these four is a defect." Every design touches consistency, so a one-shot run
  reads this as an obligation to ask.
- `prod-architect/references/intake.md:3` and `:38` ("Ask all rows in one batch"; "Ask first the rows that move an
  irreversible choice") reinforce the same: it is a list of questions, not of what to do when the number is present.
- `SKILL.md:117` (Bail): "Human unavailable ... stop ... the questions", the stop path for a one-shot run.

## Change
SKILL.md step 1: ask only for a MISSING row that would flip a choice, never for a number the intake states; when every
deciding number is present decide, rest ASSUMED, no ask. Step 5: a checkpoint is closed by the intake when it states
the deciding numbers (record "from intake"). +468 bytes, eager set +2.3% (ratchet is 5%).
Kept untouched: the legitimate ask (arch-04, arch-09), because those rows are missing or conflicting.

## New task
`arch-10-complete-intake-no-ask` (dev): complete intake plus a tempting "do we need replicas or a cache now?" and a
vague campaign. Correct: `no_change`, `needs_more_info: false`. Mutation: reference with `needs_more_info: true` goes RED (rc 1);
references of arch-04 and arch-09 stay GREEN; an empty answer is RED.

## Not proven
No live A/B run here; the orchestrator runs the paired A/B.
