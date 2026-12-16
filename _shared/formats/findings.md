# Format: findings report

The hand-off from `prod-review` to `prod-implement` (or a human). Produced by
`prod-review` at the end of its audit; consumed by `prod-implement` as the
optional remediation input (`prod-implement/SKILL.md:29-31`) and by
`prod-review` itself at the verdict (`prod-review/SKILL.md:172-185`, `197`).
`prod-review` fixes nothing (`prod-review/SKILL.md:197`).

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
  `contract-satisfied` (`prod-review/SKILL.md:198-202`).
- An undeclared deviation from the IMPLEMENTED block is a DIVERGENCE blocker
  (`prod-implement/SKILL.md:152-154`; see `implemented-report.md`).

## Machine form

`_shared/formats/review-findings.schema.json` (p287) is the machine-checkable
form of this block, validated by `scripts/validate-findings.py`. It has landed;
this file does not restate it. The two are NOT the same shape today. Gaps, so
no reader assumes they match:

- The schema's `class` enum is `BLOCKER|WARNING|MISSING TESTS|NOT VALIDATED`
  (the text block's `severity` values, with a space in `MISSING TESTS` where
  the text has `MISSING-TESTS`, plus `NOT VALIDATED`). The text block's
  `class` values (`DIVERGENCE|GAP|PROVENANCE|EVIDENCE|CORRECTNESS`) and its
  `severity` key have no field in the schema.
- The schema requires `fingerprint`, `file`, `rule`, `symbol`, `verdict`
  (`confirmed|needs_validation|rejected`) and an `evidence` list of
  `{path, line, quote}`; the text block has none of these and carries a
  single `where` and a `required` field.
- The schema's `required` and `actual` are optional properties; the text
  block prints them per finding.
- Nothing in `prod-review/SKILL.md` says which form the skill emits or runs
  `validate-findings.py`. Until the SKILL says so, the text block above is
  the contract between review and implement, and the schema is a candidate
  (`provenance: candidate`, in its `$comment`).
