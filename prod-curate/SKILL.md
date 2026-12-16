---
name: prod-curate
description: >
  Runs the batch promotion pipeline for candidate-lane tests (change-detector
  screening, mutant dedup, known-bad kata) and assembles ratification packages
  for humans; proposes only, the human ratifies. Use when a promotion batch is
  due ("curate the candidate lane", "prepare the ratification queue") or
  invariant candidates have piled up; not for promoting one test ad hoc.
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- What it is: Curation skill (mixed tier): runs the batch promotion pipeline that moves candidate-lane tests toward the blocking lane and assembles ratification packages for invariant candidates.
- Use when: a promotion batch is due ("curate the candidate lane", "prepare the ratification queue", scheduled batch runs), or invariant candidates have accumulated from prod-spec/prod-incident.
- Do not use when: someone wants a single test promoted ad-hoc (promotion is batch-only by design), or wants the ratified set edited directly (human, through the TCB flow — this skill only ever proposes).

# prod-curate — screening and ratification packages

Read `references/preamble.md` first. Promotion rules live in
`references/test-provenance.md`; invariant package format in
`references/incident-fixture.md`.

Two corpora are this skill's working capital (paths in `config.sh`):
- `PROD_REFACTOR_CORPUS`: real behavior-preserving commits from the repo's
  history (screening oracle for change-detectors).
- `PROD_KATA_DIR`: deliberately broken implementations per capability class
  (wrong rounding, dropped idempotency key, off-by-one, swallowed error).
  Two further classes belong here, both of them breakages a suite assembled
  from happy-path clauses will sail straight through — which is precisely
  what makes them worth staging:
  - **overload kata** — a retry loop with no bound, no budget and no
    shedding: correct against a fast downstream, and under a slow one each
    client retry adds load to the thing already saturated, so the system
    stays collapsed after the trigger is gone. A candidate suite must FAIL
    this kata; a suite that exercises only the nominal latency passes it, and
    that pass is the finding, because dimension 26 (overload and
    metastability) is the failure this kata stages in miniature.
  - **error-handling kata** — a handler that catches a fatal error and
    carries on: logged and swallowed, or the error variable overwritten
    before it is returned, so the caller sees success. Yuan et al., "Simple
    Testing Can Prevent Most Critical Failures" (OSDI 2014), found that 92%
    of catastrophic failures in the distributed systems they studied followed
    the incorrect handling of an error the software had ALREADY signalled,
    and that a large share of those handlers were trivially wrong. The kata
    is cheap to write for that reason, and a suite that passes it is asserting
    outputs while the error path decides the outcome.

Maintain both: every sweep, add newly-identified refactor commits and any kata
gap you found. A stale corpus screens nothing.

Dispatch per `references/dispatch.md`: the mechanical runs (steps 2–4 —
corpus replays, mutation dedup, kata runs) go to `prod-mechanic` agents;
eligibility decisions, sampling, and ratification packages stay on the
session model. Dispatch messages follow `references/dispatch-message.md`.

## Algorithm — test promotion (batch)

1. **Collect eligibles:** candidate-lane tests inside their TTL that have run
   ≥ `PROD_MIN_ADVISORY_RUNS` times with a stable record and without
   `pinning: true`. **Stable record is mechanical, not a judgement:** zero
   unexplained failures across those runs, where a failure counts as explained
   only if it is attributed to a landed defect the test was right to catch. A
   test whose failures were investigated and dismissed is NOT stable — that is
   the flake pattern arriving under a friendlier name, and promoting it puts a
   nondeterministic test in the blocking lane.
2. **Change-detector screening:** run each against every commit in the
   refactor corpus. A test that fails on ANY behavior-preserving commit is a
   change detector → reject, note the commit that caught it.
3. **Mutant-utility dedup:** run the mutation set (`PROD_MUTATION_CMD`) with
   the blocking lane alone, then blocking + candidate. A candidate that kills no mutant the blocking
   lane misses adds risk without signal → discard (recorded, not deleted
   early — TTL handles deletion). **The comparison is against the blocking
   lane ONLY, never candidate against candidate:** two candidates that kill the
   same mutant the blocking lane misses are BOTH promoted (each stands alone;
   "they kill the same mutant, so one is redundant" is the wrong instinct
   here). `PROD_RATIFY_BUDGET_PER_WEEK` caps ratification below, never the
   decisions of this batch.
4. **Kata check:** the candidate suite must FAIL on every kata for its
   capability. Passing a known-bad implementation means the oracle points the
   wrong way; scores cannot detect that — this check exists for it.
5. **Sample for human review:** `PROD_PROMOTION_SAMPLE_PCT` (default 20%) of
   survivors, chosen randomly, presented with their citations.
6. **Emit the promotion batch PR:** survivors re-headed as `derived` (with the
   reproducible derivation shown) — targeting the blocking lane but merging
   only with human approval. Body: per-test screening evidence table.

## Algorithm — invariant ratification queue

1. Collect candidates from `PROD_RATIFY_QUEUE_DIR` (where prod-spec plans,
   prod-incident packages, and counterexample-search runs deposit them).
2. **Mechanical pre-filter, before any human sees them:**
   - falsifiability: package has BOTH passing runs and a concrete violating
     trace; missing either ⇒ back to author with the gap named.
   - contradiction-check vs declared capability contracts ⇒ CONFLICT rejects
     (or flags the contract itself for human attention — never both silently).
   - duplicates/implications vs the ratified set: **DROP** when the candidate
     is a restatement of, or is strictly implied by, a ratified invariant —
     record the invariant id it duplicates, so the drop is auditable rather
     than a disappearance. **MERGE** when the candidate is strictly STRONGER
     (it holds everywhere the ratified one does, and somewhere it does not);
     the merge is a proposal to REPLACE the ratified statement and therefore
     goes through ratification like any other, never as an edit.
3. **Respect the budget:** at most `PROD_RATIFY_BUDGET_PER_WEEK` per service
   reach the human, ranked by (incident-derived first, then coverage of
   uncovered capabilities). Overflow expires back to the queue — scarcity is
   what keeps review real.
4. **Package for minutes-not-hours:** one page per candidate — statement,
   both-direction evidence, contradiction result, soak counters if available,
   and a one-line "what breaks if this is wrong".

**A demo's negative path is a kata.** Every demo in `demos/INDEX.md` ships a
control that breaks the property on purpose and must exit non-zero — which is
exactly the known-bad implementation `PROD_KATA_DIR` wants. Harvesting them is
cheaper than authoring katas from scratch, and they come pre-proven to fail.

## Guardrails

- Preamble §3: you touch the blocking lane and `verification/ratified/` ONLY
  through PRs that require the human approval flow. No exceptions for
  "obviously fine" batches.
- Screening evidence is part of the batch PR — an unevidenced promotion is a
  laundering vector even when every test is good.
- Never promote to fill a metric. An empty batch is a valid outcome.

**A kata is not only a broken implementation — it can be a broken GATE.** The
katas this skill screens against are deliberately wrong code that a candidate
suite must fail. The same technique applies one level up and is cheaper: a
fixture repo where a dimension's property is deliberately FALSE, which the
probe row must fail. Measured 2026-08-29: four rows in this framework's own
probe PASSED such a fixture (an empty check-fast recipe, a zero-byte nightly
workflow, a `cosign sign` satisfying a row named artifact-PROVENANCE). Those
fixtures belong in `PROD_KATA_DIR` beside the code katas, for the same reason.

## Bail

Preamble format, and the two corpus gaps have DIFFERENT blast radii — joining
them with "or" hid that:

- `PROD_REFACTOR_CORPUS` < 5 commits (floor fixed by design) blocks the WHOLE
  batch: screening cannot discriminate for any capability, so nothing in the
  batch has been screened.
- A capability with no katas blocks only THAT capability's candidates. They are
  HELD for the next batch, not rejected — a missing kata is a gap in the
  oracle, and rejecting a candidate for it would record a verdict the screening
  never reached. The rest of the batch proceeds.

Either way the bail names the corpus gap; building corpus is the prerequisite
task, not a reason to skip screening.
