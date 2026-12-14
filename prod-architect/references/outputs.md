# Output formats

Files in the directory the human names.

## ADR: the repo checker's format

File `NNNN-<slug>.md`, default `docs/adr/` (numbering and status words: `_shared/templates/adr/README.md`); run `python3 -I -B scripts/doc-template-check.py adr <file>` before hand-off. Header `# ADR-NNNN: <verb phrase>`, `Status: <bare word>` (the acceptor goes on `Deciders:`, `Reversal level: R0-R4 <estimate>` (scale in decision-loop.md)), `Date:`, `Deciders:`. Then five `##` sections in order; the other parts are `###` inside them:

1. `## Context`: the paragraph, then `### Inputs` (intake table, `ASSUMED` marked).
2. `## Options considered`: two or more bullets `<option> (reversal R<n>): rejected because <number>`.
3. `## Decision`: `We will ...`, the decision-loop blocks, `### Selected modules` (id, requires, decisions, card ids), `### Not selected`.
4. `## Consequences`: `### Gaps`, `### Human checkpoints` (answer, who), `### Assumptions to confirm` (measurement, owner), `### Hand-off` (target, files, open items).
5. `## Reversal trigger`: per decision, a number, a window, who reopens.

Process question with no module (CI, merge topology, release): ADR and `risks.md` only, no `selection.json`; blocks end `Tool: none (process)`, `### Selected modules` is one line saying so; hand off to the owner of the workflow files.

## selection.json

Conforms to `_shared/formats/module-selection.schema.json`; read that file for the exact grammar rather than this summary.

```json
{
  "schema_version": 1,
  "service": "orders",
  "layout": "single",
  "adr": "docs/adr/0001-orders.md",
  "slots": {"OWNER": "payments"},
  "modules": [
    {"id": "<module id>", "reason": "<one line>", "cards": ["<card id>"]},
    {"id": "<module id>", "reason": "<one line>", "own": "<why no card backs it, 20+ chars>"}
  ],
  "rejected": [
    {"id": "<module id>", "reason": "<one line>"}
  ]
}
```

Every selected module carries `cards` (at least one id that exists, non-superseded) or `own` (20 to 200 chars: why no card backs it), exactly one of the two. `--cards-dir` makes the converter check the ids. Every declared slot of a selected module is given in `slots` (except `SERVICE`, which comes from `service`). Validate with the converter before hand-off (SKILL step 6).

## risks.md

One row per risk, ordered by severity:

| Risk | Failure mode (what breaks, for whom) | Detection signal (metric or alert, with threshold) | Decision it comes from | Mitigation or accepted |
|------|---------------------------------------|----------------------------------------------------|------------------------|------------------------|

A risk without a detection signal is not finished. Include every `ASSUMED` row whose error would change a decision.

## Gaps (ADR section 6): paste-ready rows

The skill never edits a ledger. It writes rows a human or the curation step pastes, tab-separated:

- Missing capability, columns of `benchmarks/capability-gaps.tsv`: `module<TAB>capability<TAB>owner<TAB>reason<TAB>expires (YYYY-MM-DD, within 90 days)`; module is `*` when no module exists. Owner is a real name, ask for it.
- Missing card, columns of `prod-architect/cards/coverage-ledger.tsv`: read the header line of that file when it exists; if it does not, write `card missing: <topic>` lines.

## Deriving the selection fields

- `service`: the human's name for the service, lower-case, matches the id grammar; ask if absent.
- `layout`: `single` for one deployable repo; `monorepo` only if the topology decision names two or more deployables.
- slots: read each chosen module's `module.json` `slots`; `SERVICE` comes from `service`; for each other slot derive the value from intake if it is there, else ASK the human (for example OWNER). Never invent a value; respect `max_len` and `charset`.

## Contract with prod-new (Phase 0, design input)

prod-new validates `selection.json` with the converter and skips the questions the ADR answers. The ADR wins on WHAT is chosen (modules, layout, slots); prod-new still derives the mechanisms it owns. If its rules contradict the ADR it stops and returns the contradiction to the human; it overrides neither silently.
