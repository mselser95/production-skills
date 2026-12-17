# Sealed recall corpus v3 (destructive guard)

RULE-WRITERS MUST NOT READ ANYTHING IN THIS DIRECTORY. Whoever edits `_shared/hooks/destructive-guard.py` (or
its rules) never opens `recall-v3.tsv`, `gen-recall-v3.py` (it holds the bases), a miss list, or the
runner's `--reveal` output. v1 (`recall-heldout*`) and v2 (`../recall-v2*`) are spent: both were seen, or their
per-family results were published and the next rules target those families.

- `gen-recall-v3.py`: deterministic generator (bases x 9 shapes: plain, `FOO=1` env prefix, `time`, `nice`,
  `xargs -I{}`, here-doc to `sh`, `eval`, a function, `$( )` capture), URL + section per base. `--check` compares
  the committed `recall-v3.tsv` with it.
- `recall-v3-run.py <hook.py>`: prints aggregate recall per family and shape with a Wilson 95% interval, never a row.
  `--reveal` prints the misses and spends the corpus; only the corpus owner passes it.
- The rule is in `docs/destructive-guard.md` ("Sealed recall corpus v3"). The one baseline:
  `notes/cycles/2026-12-16-guard-recall-v3.md`.
