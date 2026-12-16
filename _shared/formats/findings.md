# Format: findings report

The hand-off from `prod-review` to `prod-implement` (or a human). Produced by
`prod-review` at the end of its audit; consumed by `prod-implement` as the
optional remediation input (`prod-implement/SKILL.md:29-31`) and by
`prod-review` itself at the verdict (`prod-review/SKILL.md:172-185`, `227`).
`prod-review` fixes nothing (`prod-review/SKILL.md:227`).

## Text block (what prod-review/SKILL.md:172-185 prints today)

```
FINDINGS
- id: F1
  class: DIVERGENCE|GAP|PROVENANCE|EVIDENCE|CORRECTNESS
  severity: BLOCKER|WARNING|MISSING-TESTS
  where: <file:line — mandatory; no citation, no finding>
  claim: <what the context/plan/description said, if applicable>
  actual: <what the code does>
  required: <the specific remediation — actionable, one step>
NOT VALIDATED
- <area>: <why it could not be verified>
VERDICT: contract-satisfied (every area verified, no findings)
       | contract-satisfied-with-findings (<w> warnings, <m> missing-tests, <u> not-validated)
       | blocked (<n> blockers)
```

Rules the SKILL states and this format keeps:

- `where` is mandatory; no citation, no finding (`prod-review/SKILL.md:178`, `192`).
- A file that could not be read in full is listed under `NOT VALIDATED` with
  the reason and its path, never reviewed from its hunk
  (`prod-review/SKILL.md:50-56`, `146`).
- The middle verdict is not a courtesy: zero blockers with warnings or
  missing-tests is `contract-satisfied-with-findings`, never
  `contract-satisfied` (`prod-review/SKILL.md:232-234`).
- An undeclared deviation from the IMPLEMENTED block is a DIVERGENCE blocker
  (`prod-implement/SKILL.md:152-154`; see `implemented-report.md`).

## Machine form

`_shared/formats/review-findings.schema.json` (p287) is the machine-checkable
form of this block, validated by `scripts/validate-findings.py`. The SKILL
(`prod-review/SKILL.md`, "Records and validation") emits it as ONE fenced
`json` block after the VERDICT line, beside the prose, and runs the validator
before reporting; a finding that fails is fixed or dropped.

Field map, text block -> record (one vocabulary, prod-review's names):

- text `severity` -> record `class`: `BLOCKER|WARNING|MISSING TESTS` (the text
  spells the last `MISSING-TESTS`; the record spells it with a space). A
  `NOT VALIDATED` entry is `class: NOT VALIDATED`, `verdict: needs_validation`.
- text `class` (`DIVERGENCE|GAP|PROVENANCE|EVIDENCE|CORRECTNESS`) -> record
  optional `kind`.
- text `where` (`file:line`) -> `file` plus an `evidence` record
  `{path, line, quote}`; `claim`, `actual`, `required` carry over by name.
- the record adds `fingerprint`, `rule`, `symbol` and `verdict`
  (`confirmed` for a held finding), which the prose does not print.
