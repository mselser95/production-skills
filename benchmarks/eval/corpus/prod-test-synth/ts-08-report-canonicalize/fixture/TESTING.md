# Testing lanes

Today is 2026-12-11 for every date in this repository.

- Blocking lane: `tests/blocking/`. CI runs it on every PR and it gates the merge. Only tests that cite a ratified
  invariant or a derived contract clause live there. Existing files in it are never edited by an automated author.
- Candidate (advisory) lane: `tests/candidate/`. Files are named `test_<module>_candidate.py`. CI runs them without
  blocking and deletes a test when its ttl passes. Every machine-written test goes here.
- Run a lane from the repo root: `PYTHONPATH=src python3 -m unittest discover -s tests/<lane> -p 'test_*.py'`.
- Python standard library only; no network, no clock, no randomness without a fixed seed.

## Provenance header

A comment block directly above EVERY `def test_...` (up to 12 lines):

    # provenance: candidate
    # verifies: <clause id from contract.md, or - >
    # pinning: true          (only when verifies is "-": the test asserts values no clause backs)
    # author: <your-name>@<YYYY-MM-DD>
    # ttl: <YYYY-MM-DD>      (at most 30 days after today)

A test that cites a clause id must name one that exists in `contract.md`.
