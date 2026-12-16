# Eager load of prod-new and prod-bootstrap, 2026-12-16

Source: format study idea 6 (the eager reference set is the biggest per-invocation cost).

## How the probe computes EAGER

`_shared/probes/skill-weight.sh` rule (c): SKILL.md plus the backticked `references/<path>` tokens of the first paragraph containing
"Read `references/preamble.md` first", minus CONDITIONAL units (a unit that begins with "If ", contains "also read" or "only where").
So a pointer written "at Phase N, also read `references/X`" is on demand and not counted.

## Before and after (approx tokens, bytes/4, gated)

| skill | eager before | eager after | files read up front after |
|---|---|---|---|
| prod-new | 62027 | 7351 | SKILL.md, preamble.md |
| prod-bootstrap | 18393 | 7382 | SKILL.md, preamble.md |

Reachable sets are unchanged (prod-new 75862 -> 76005, prod-bootstrap 73698 -> 73765, the added pointers only). Both eager sets are now
under the 64000-byte ceiling, so the two eager liabilities in `registries/waivers.yaml` were removed (the probe fails a stale one).

## Where each moved file is now read (no content deleted, no rule moved out of SKILL.md)

| skill | file | bytes | read at |
|---|---|---|---|
| prod-new | tier-policy.yaml | 58242 | start of Phase 1, before proposing tier and capability classes |
| prod-new | mechanism-derivation.md | 37863 | Phase 1b (already cited there; Phase 2 repeats it) |
| prod-new | dimensions.md | 117712 | start of Phase 2 (scaffold) |
| prod-new | verification-probes.md | 5460 | start of Phase 3 |
| prod-bootstrap | mechanism-derivation.md | 37863 | start of Phase 1b |
| prod-bootstrap | resolved-context.md | 1757 | start of Phase 3 (spec fields) |
| prod-bootstrap | change-plan.md | 4689 | start of Phase 5 |

Unchanged: preamble.md stays first; `domain-boundaries.md` stays conditional before Phase 1.

## Behaviour risk

- prod-new: tier-policy.yaml is still read before the first decision (Phase 1 proposals), so the Phase-1 risk is only that the agent
  reads it a step later than before. The larger risk is dimensions.md (117 KB) now arriving at Phase 2: an agent that already
  scaffolded from the preamble and the derivation may skip it and miss a dimension. Phase 3 still checks against acceptance.md.
- verification-probes.md moves to Phase 3: an agent could author gate scripts in Phase 2 without the "verify the effect" guidance.
- prod-bootstrap: change-plan.md and resolved-context.md arrive late; an agent that drafts the gap report (Phase 4) with task
  stubs could use the wrong task format before Phase 5.
- Each pointer is a sentence inside a phase, so a skimming agent can skip it; the probe cannot see whether it was followed.

## Measurement plan (not run; no live eval here)

When the behaviour/format grader split lands, run an A/B on prod-new (and prod-bootstrap) tasks: arm A = master before this change,
arm B = this change, same tasks and seeds, N per arm sized for the grader's noise. Score BEHAVIOUR only (dimension coverage of the
scaffold, tier and class chosen, mechanism verdicts, non-vacuity evidence, change-plan task format), not format. Also log per run which
references were actually read (tool trace), to count skipped pointers. Regression = behaviour score down beyond the noise band, or
any pointer read in under half of the runs. Report the eager and total input tokens per run alongside.
