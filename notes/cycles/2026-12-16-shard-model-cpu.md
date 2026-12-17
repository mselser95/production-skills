# Shard model with a runner-CPU covariate, 59 runs (p333) -- NULL RESULT, benchmarks/shard-model.tsv unchanged

Trigger: the refit at >= 30 runs (notes/cycles/2026-12-14-shard-time-model.md, "runner dataset at 59 runs"). Data: `benchmarks/runner-shards.tsv`,
59 runs (49 at 32 shards: 1565 rows; 10 at 16 shards: 160 rows), CPU model per shard (7 models). Analysis computed inline (no script kept).

## Method and a caveat

The tsv carries each shard's ACTUAL suite-wall sum and max, not per-suite names, so the per-suite weights of `shard-model.py fit` cannot be rebuilt.
Both models below therefore take `S = suite_wall_sum_s`, `M = suite_wall_max_s` as the work features (an oracle for the packer's weights: the
errors are lower than the committed model's 25 s p90, which uses medians). The comparison is fair (same features), the absolute level is not the planner's.
Leave-one-RUN-out: fit on the other runs, score every shard of the held-out run; error = |predicted - job_wall_s|, over all rows.

## Results (seconds)

| regime | model | LOO mean | LOO p90 | mean per-run p90 | LOO max |
|---|---|---|---|---|---|
| 32 shards | base `a*S + b*M + c` | 8.75 | 17.96 | 17.40 | 155.6 |
| 32 shards | CPU scales the work (factor = CPU median calib / global) | 11.32 | 21.54 | 20.64 | 159.9 |
| 32 shards | + per-CPU additive offset (mean base residual) | 7.65 | 16.16 | 16.24 | 156.1 |
| 32 shards | the shard's OWN calib_ms scales the work (oracle) | 17.91 (11.29 trimmed) | 33.87 (20.84) | 33.09 | 1556.9 (143.0) |
| pooled, `a` per regime | base | 9.54 | 20.12 | 20.74 | 155.0 |
| pooled, `a` per regime | + per-CPU additive offset | 8.52 | 19.41 | 19.43 | 155.6 |

Base coefficients over all 49 32-shard runs (calib<2000 trimmed): a 0.091, b 0.901, c 24.5, residual sd 15.0 s. Gain of the best CPU form
(additive offset), 32 shards: mean -12.6 %, p90 -10.0 % (17.96 -> 16.16, a 10.02 % edge), mean per-run p90 -6.7 %; pooled p90 -3.5 %. The multiplicative
forms are WORSE (+20 % p90): a faster CPU does not shrink the work term, a slow one adds a roughly fixed amount. Success-only subset (992 rows) gives the same ordering.

## Irreducible CPU share (the planning view)

At planning time the runner is not assigned, so the only CPU term a planner can use is the expected mix, a constant that the model's `c` already
holds: the planning model with a CPU covariate IS the base model (0 % gain). What CPU assignment adds is therefore the spread no packing can remove:
- Between-CPU differences carry 9.2 % of the base model's residual sum of squares (4.7 % of its sd); 90.8 % of the residual is not CPU.
- Mean base residual by CPU model: Xeon 6975P-C +10.1 s (249 rows); EPYC 9V74 -0.6; 9V45 -2.9; Xeon 8573C -1.3; EPYC 7763 -2.6; Xeon 6973P-C -4.2;
  Xeon 8370C -3.9. Within one CPU model the sd is 10-15 s, the same as pooled: the lottery inside a CPU model dwarfs the lottery between them.
- In p90 terms CPU knowledge would take 1.8 s of 18 s. A better packing cannot remove either: the ~16 s p90 is per-shard noise
  (neighbour suites in the pool, runner load), not assignment.

## Decision

Rule: commit the refit only if the LOO error improves by > 10 % at 32 shards. The one form that helps needs the CPU known after the fact, so it
cannot enter the planner; its p90 gain is 10.0 % (the bar sits on the edge), the per-run p90 gain 6.7 %, the pooled 3.5 %. Null result: no change to
`benchmarks/shard-model.tsv` (stamps `fitted-shards 32..32`, `fitted-sum 76..232`, `fitted 2026-12-16` stand, range guards untouched),
`scripts/shard-model.py`, `selftest-weights.tsv`, `EVIDENCE_SHARDS` or `pr.yaml`. Reopen only if the planner gets a way to choose the runner class, or
when per-suite names are kept in the dataset so the weights-based refit can be redone on the 59 runs.
