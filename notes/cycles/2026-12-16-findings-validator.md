# Findings validator: records instead of prose (p287)

Idea adopted from the factories study (idea 1): a review finding is a JSON record, and a script checks the record mechanically.
Our own format and code; nothing copied.

## What landed

- `_shared/formats/review-findings.schema.json`: one record per finding (id, fingerprint, file, rule, symbol, class, verdict, claim,
  evidence[]). `additionalProperties:false` everywhere. The required fields differ per verdict: `confirmed` needs actual, required and
  at least one evidence record; `needs_validation` needs validation_needed; `rejected` needs rejection_reason.
- fingerprint = first 16 hex of sha256(file|rule|symbol), each normalised (case, whitespace, `./`); NO line number, so a finding
  survives an edit above it. The validator recomputes it and refuses a duplicate root cause.
- `scripts/validate-findings.py` (`python3 -I`, stdlib only). Schema check always; with `--repo DIR` every evidence record must name a
  regular file whose real path (symlinks resolved) is inside DIR, a line within the file, and a quote on that line or within +-2 lines.
  Limits: 1 MiB input, depth 8, 500 findings, 20 evidence per finding, 8 MiB cited file. One message per violation, exit 1.
- `scripts/tests/validate-findings-selftest.sh`: valid green; each required red case; a mutant with the range check dropped no longer
  reports the range violation.

## Wiring proposal (NOT done here; prod-review/SKILL.md is under edit by another agent)

1. prod-review keeps its prose report for humans but its last step emits `findings.json` beside it, one record per FINDINGS entry
   (`class` maps BLOCKER/WARNING/MISSING-TESTS to the schema's spelling; NOT VALIDATED entries become `verdict: needs_validation`).
2. The reviewer runs `python3 -I scripts/validate-findings.py findings.json --repo .` before reporting and fixes or drops any record
   it names. A record that cannot be made to validate moves to NOT VALIDATED rather than being reported as a finding.
3. The orchestrator re-runs the same command on the returned file (the reviewer's own run is not evidence). A non-zero exit is a
   rejected review, not a warning.
4. Only after the A/B below shows a win: add the output format to prod-review's Output section and `_shared/formats` index, and a
   gate that fails a merge whose review artifact does not validate.

## Measurement plan (A/B, seeded-defect review tasks)

- Tasks: the existing seeded-defect review tasks (known defect, known location), unchanged.
- Arms: A = prose findings (today). B = records plus the validator run before reporting. Same model, same tasks, same seeds; N runs per task
  and arm large enough that a 5-point difference in false-citation rate is detectable.
- Count per run, by running the validator over arm A's prose after hand-transcription to records (so both arms are scored by the same code):
  false citations (path missing/outside, line past EOF, quote absent), true findings caught, false blockers, tokens, wall time.
- Primary: false citations per review. Guard rails: seeded defects caught must not fall; tokens must not rise by more than the
  validator saves in rework. Report the counts, not a verdict word.
- Kill criterion: no drop in false citations, or a drop in defects caught, then the records stay an optional output.
- Residual: the validator proves a citation exists and the quote is there; it does not prove the claim about it is right. Absence claims
  ("nothing calls X") need their own search evidence and stay under review-depth rules.
