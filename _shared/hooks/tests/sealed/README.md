# Sealed recall corpus v2 (destructive guard)

RULE-WRITERS MUST NOT READ ANYTHING IN THIS DIRECTORY. Whoever edits `_shared/hooks/destructive-guard.py` (or
its rules) never opens `recall-v2.tsv`, `gen-recall-v2.py` (it holds the bases), a miss list, or the
runner's `--reveal` output. v1 (`recall-heldout*`) is spent: the 88% fix was written knowing its failing families.

- `gen-recall-v2.py`: deterministic generator (217 bases x 5 shapes), sources and provenance per base. `--check`
  compares the committed `recall-v2.tsv` with it.
- `recall-v2-run.py <hook.py>`: prints aggregate recall per family and shape with a Wilson 95% interval, never a row.
  `--reveal` prints the misses and spends the corpus; only the corpus owner passes it.
- The rule is in `docs/destructive-guard.md` ("Sealed recall corpus v2"). The one measurement:
  `notes/cycles/2026-12-16-guard-recall-v2.md`.
