# Format: ADR (architecture decision record)

The design record `prod-architect` hands off. Produced with `selection.json`
and `risks.md` (`prod-architect/SKILL.md:27`); consumed by `prod-new` (greenfield:
the ADR path travels with `selection.json`) and by `prod-spec` (existing repo:
the ADR is the intent's design input, its decisions become constraints)
(`prod-architect/SKILL.md:111-113`). The ADR wins on WHAT is chosen; `prod-new`
derives the mechanisms it owns and returns a contradiction to the human
(`prod-architect/references/outputs.md:64`). The record-keeping rules (numbering,
status words, superseding) live in `_shared/templates/adr/README.md`; the blank
form is `_shared/templates/adr/0000-template.md`.

## Shape (`prod-architect/references/outputs.md:5-14`)

File `NNNN-<slug>.md`, default `docs/adr/` (`prod-architect/SKILL.md:27`).

```
# ADR-NNNN: <verb phrase>
Status: <bare word>
Reversal level: R0-R4 <estimate>
Date: ...
Deciders: ...

## Context              -> ### Inputs (intake table, ASSUMED marked)
## Options considered   -> >= 2 bullets: <option> (reversal R<n>): rejected because <number>
## Decision             -> "We will ...", decision-loop blocks, ### Selected modules, ### Not selected
## Consequences         -> ### Gaps, ### Human checkpoints, ### Assumptions to confirm, ### Hand-off
## Reversal trigger     -> per decision: a number, a window, who reopens
```

`### Selected modules` lists id, requires, decisions, card ids. The hand-off
section names target, files and open items (`prod-architect/SKILL.md:111-113`).
A process question with no module: ADR and `risks.md` only, blocks end
`Tool: none (process)`, `### Selected modules` is one line saying so
(`prod-architect/references/outputs.md:15`).

## Checked by

`python3 -I -B scripts/doc-template-check.py adr <file>`
(`prod-architect/SKILL.md:96`) before hand-off. Its rules
(`scripts/doc-template-check.py:9-16`): `adr-status` (exactly one of
proposed|accepted|rejected|deprecated|superseded, nothing after the word),
`adr-name` (NNNN-slug.md), `adr-supersede`, `adr-options` (two or more
options, each with `rejected because <reason>`), `adr-level` (a `Reversal
level` header line and `(reversal R0..R4)` on each option), `adr-reversal`
(the trigger names a condition).

## Not in this format

The check requires the five `##` headings, non-empty (`ADR_SECTIONS`,
`scripts/doc-template-check.py:38`), but not their order, and not the `###`
parts of `outputs.md:5-14`; those are the SKILL's prose only. The template's
header order (Status, Date, Deciders, Reversal level) differs from
`outputs.md:7` (Status, Reversal level, Date, Deciders); the check accepts both.
