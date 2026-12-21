# Running the preregistered A/B (skill vs superpowers) -- owner guide

Prereg: `prereg/2026-12-21-heldout-skill-vs-superpowers.yaml` (96 held-out tasks, 2 arms, looks at 25/50/75/96 pairs, sequential exact McNemar). Its 210 grader digests were regenerated on train/v15 and `lib/prereg.py check` passes.

**Run it OUTSIDE any agent sandbox** (your own Mac terminal; the cells and graders use `sandbox-exec`, which cannot nest). From the repo root:

```
EVAL_LIVE=1 benchmarks/eval/run-prereg.sh benchmarks/eval/prereg/2026-12-21-heldout-skill-vs-superpowers.yaml --ext-root <path to obra/superpowers @ 522986dabe61efd8bee711a6ffe30df679cf6195>
```

You need a claude credential (the harness's usual one). Optional: `--cap <usd>` (default 62), `--out <results.jsonl>` (default `benchmarks/eval/results/2026-12-21-heldout-skill-vs-superpowers.jsonl`), `EVAL_MODEL_CLAUDE`.

- **Cost.** USD 0.31 a cell (the prereg's estimate), 2 cells a pair. Worst case 96 pairs = USD 59.52; the early stop makes it about USD 46 expected at D=.30, and a futility stop at look 25 costs about USD 15.5. It stops before any cell that would take the spend past the cap (the log's actual `cost_usd`, or the mean observed cost once it exceeds the estimate; a cell with no cost counts at its task cap).
- **Stops.** At each look the sequential rule decides: efficacy (`SUPPORTED` if skill is ahead, `NOT SUPPORTED (superpowers ahead)` otherwise), futility, or the final look at 96 pairs. The last line printed is `VERDICT: ...`. Exit 0 = decided, 10 = stopped at the cap with no decision, 2 = refused (digests differ from the tree, a sandbox, no credential), 3 = a cell could not run, 4 = the log was not append-only or a cell wrote no row.
- **Resume.** Re-run the same command: it reads the log, never re-pays a done cell, re-runs a cell without a verdict once, then skips its pair (reported as `skipped=N`, never a tie). Spend counts across runs through the prereg's ledger (`.spend/`) and the tracked `spend-watermarks.tsv`: commit that file with the results.
- **Log.** Append-only: the first bytes are re-hashed after every cell and the run aborts if they change. Commit the results file; `report.py <results.jsonl> --prereg <prereg>` gives the stratified companion.
- Why not `ext-ab.sh`: it takes all tasks at once, gates the whole run's p90 estimate (192 cells) against the cap and cannot stop at a look. `run-prereg.sh` keeps its ledger and run-token rules (`run.sh` accepts its cells).

Selftest (stub `claude`, no network): `bash scripts/tests/run-prereg-selftest.sh`.
