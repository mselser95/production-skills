# Review of DeadInternetStudios/100x-engineer-skill (2026-11-27)

Source: https://github.com/DeadInternetStudios/100x-engineer-skill (MIT, created 2026-11-23, single anonymous
author, 855 stars). Read through a summarising fetch: README, docs/verification.md, docs/install.md, ci.yml,
NOTICE.md, evals/PROTOCOL.md, SKILL.md, references/properties.md, references/must-not-break.md. NOT read: lib/*.mjs,
the other skills, tests. The owner asked (2026-11-27) to check it before Phase 2.

## Claims that do not hold
- "1,000 PRs/month, rollback < 2%": no method, data or definition. Only a token-usage screenshot.
- "Formally verified": an explicit-state checker (assets/property-checker.mjs) over an agent-written model whose
  steps call the project's functions. Not a proof of the shipped code; its CI does not run it.
- Its own eval reads "not shown" (7-2 over 9 decisive pairs, p=0.18), mockup mode only, briefs by the authors.

## Worth adopting (ordered)
1. Eval protocol with controls (evals/PROTOCOL.md): identical controls (A vs A) to measure noise, planted
   controls, leak scan, swapped-order judging, sign test, Wilson interval, default verdict "not shown".
   Our gap: a blind "flag every changed line" answer passes 16 of 18 seeded prod-review tasks (Opus round 3 on
   the eval sandbox, 2026-11-27) — the grader barely penalises false positives. A planted control catches that.
2. Honest level per check: exhaustive / bounded / sampled; never "verified" for a sampled check. Fits the
   evidence record (a column) and prod-test-synth output.
3. Property ledger with covers_hash staleness: a proof goes stale when the files it covers change. Same idea
   as our content-addressed gate cache, applied to invariants (`verification/ratified`).
4. Six-property recipe (state, transitions, preconditions, postconditions, invariants, liveness, each a
   sentence that can be false) + a small explicit-state checker driving real functions: a candidate generator
   for prod-test-synth on domain state machines. First Phase 2 PoC candidate.
5. Claim labels in reports: measured / inferred / guess.

## Already ours
Mutation proof per check; bounded retry budgets; multi-host install; a finish gate that demands evidence.

## Risks if installed
Hours per run; downloads Playwright and an SDK into ~/.100x; `npx skills add` sends anonymous install counts.
Copying text from its pstack-derived parts needs the attribution in NOTICE.md; ideas are free to reuse.
