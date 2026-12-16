# Shard model: two regimes, one extrapolation guard (p305, 2026-12-16)

Why: the model of `scripts/shard-model.py` (fitted only at 32 shards) predicted a 108 s largest shard at N=16; 244 s was measured (n=7,
`2026-12-16-ci-wall-trend.md`). A fit made in one regime decided a change to another.

Data: the 10 green 32-shard master runs of `benchmarks/runner-shards.tsv` (320 shard jobs) and the 7 sixteen-shard runs 49899196317,
49899442688, 49902531082, 49904263635, 49905483189, 49905962684, 49908005198 (112 shard jobs), each shard's job wall against its per-suite
`results.tsv` seconds (`shard-model.py fetch` format). Weights = per-suite medians of the 32-shard runs (the deployed regime).

## 1. The fit per regime, pooled, leave-one-run-out (wall = a*sum + b*max + c, seconds)

| fit | n | a | b | c | in-sample MAE | LOO MAE | LOO p90 | mean error of the predicted max shard (LOO) |
|---|---|---|---|---|---|---|---|---|
| 32 shards, weights | 320 | 0.129 | 0.813 | 23.1 | 11.1 | 11.3 | 25 | -28 s |
| 16 shards, weights | 112 | 0.320 | 0.592 | 9.6 | 26.0 | 26.2 | 56 | -61 s |
| pooled, weights | 432 | 0.244 | 0.585 | 22.4 | 16.9 | 17.2 | 36 | -38 s |
| pooled + a shifts at 16 (one model) | 432 | 0.143 (+0.100 at 16) | 0.793 | 21.5 | 15.2 | 15.4 | 32 | -43 s |
| 32 shards, measured sums | 320 | 0.093 | 0.860 | 26.3 | 7.6 | 7.7 | 17 | -7 s |
| 16 shards, measured sums | 112 | 0.271 | 0.368 | 20.8 | 16.3 | 16.4 | 32 | -25 s |
| pooled, measured sums | 432 | 0.150 | 0.780 | 23.2 | 10.8 | 11.0 | 25 | -14 s |

Cross-regime: the 32-shard fit predicts the 16-shard shards 29 s too low on average (MAE 33 s; predicted max 133 s vs 261 s measured). The
16-shard fit predicts the 32-shard shards well on average (bias +2 s) but the 32-shard max (242 s, one slow runner) is outside both.

Does one model fit both? No, not with a single `a`: pooling doubles the error against the 32-shard fit (LOO MAE 11.3 -> 17.2 s). One model fits
both only with a regime-dependent `a` (pooled + shift: LOO 15.4 s, about as good as the two separate fits taken together, 16.5 s).

Which term changes: `a`, the cost per second of suite weight on a shard, 0.13 at 32 shards and 0.32 at 16 (measured sums 0.09 -> 0.27). At 32 shards a
shard holds about 145 s of weight, the pool of 4 on a 4-vCPU runner is rarely saturated and the longest suite (`b` 0.8) decides; at 16 shards a
shard holds about 290 s, the pool is full and the wall approaches sum/4 plus contention (a = 0.27 is 1.1x of 1/4). `c` is the setup cost, the same
in both (about 21-26 s on the fits with measured sums; the weights-only 16-shard fit's 9.6 s trades against its larger `a`). Cache warmth is not the
cause: measured suite seconds over weight is 1.01 at 32 shards and 1.11 at 16. The per-suite durations themselves inflate with the load per
runner (service-java-b 78 -> 125 s, service-kotlin-d 59 -> 111, service-elixir-a 58 -> 103, service-scala-a 63 -> 113, land-lock 70 -> 97), which is
the same concurrency effect seen from the suite side: a weight is only valid in the regime it was measured in.

## 2. Re-weight (>= 5 measurements: all five have n = 10 at 32 shards; the 16-shard n = 7 is NOT used, it is another regime)

| suite | was | now | 32-shard range | note |
|---|---|---|---|---|
| service-java-b | 42 | 78 | 47-92 | over 60: `time-budget.tsv` row |
| service-kotlin-d | 28 | 59 | 28-61 | |
| service-elixir-a | 26 | 58 | 26-62 | |
| service-scala-a | 45 | 63 | 32-69 | over 60: `time-budget.tsv` row |
| land-lock | 40 | 70 | 53-87 | over 60: `time-budget.tsv` row |

The three over 60 s are debt made visible, not a fix: the suites are still slow.

## 3. The guard

`benchmarks/shard-model.tsv` now carries `# fitted-shards: 32..32` (written by `fit`, a comment: the key set is unchanged). `predict` and `check` count the
shards of the plan and, outside that range, print `WARNING shard-model: EXTRAPOLATION ...` on stderr; `--strict` makes it exit 2. The committed
coefficients are the 32-shard refit on the new weights (a=0.1289 b=0.8126 c=23.05). Selftest: 10 new cases, among them the warning at an unseen N and a
mutation that removes the guard (5 cases go RED). `make shard-plan-check` at 32 passes (largest 111 s: select-example-selftest, time-budget debt).

## 4. N sweep with the refitted (regime-aware) model

Model: the pooled one-model fit above with `a(N)` linear in 1/N between the two measured regimes (a(32) = 0.143, a(16) = 0.243), so N = 20 and 24 are
interpolation and N = 12 is extrapolation (outside 16..32: treat as an upper-bound guess). Plan per N: `evidence-record.sh --shard-plan N` (the real packer). Draws:
shard job = prediction + a residual sampled from the nearest regime (sd 15.7 s at 32, 33.9 s at 16), scheduled FIFO on the 20 hosted-runner slots,
then 95% intervals over 200 bootstrap refits that resample the runs. Check against measurement: simulated shard-phase end 207 s at 32 and 222 s at 16;
measured (first shard start to last shard end) 223 s (n = 10) and 242 s (n = 7).

| N | predicted largest shard | shard-phase end, median / p90 | 95% interval (bootstrap) |
|---|---|---|---|
| 12 | 214 s (extrapolated) | 271 / 293 | 218 .. 303 |
| 16 | 159 s | 222 / 244 | 173 .. 248 |
| 20 | 131 s | 198 / 216 | 155 .. 221 |
| 24 | 114 s | 215 / 259 | 175 .. 279 |
| 32 | 108 s | 207 / 221 | 188 .. 304 |

Recommended N: 20, shard-phase end 198 s (95% 155 .. 221), against 207 s (188 .. 304) at 32. Paired over the bootstraps the gain is -10 s (95% -21 .. +2),
P(20 faster) = 0.94: small, and the interval touches zero. 16 is slower than 32 (as measured), 12 is worse, 24 is no better than 32. The largest predicted
shard at 20 is 131 s, over the 110 s budget (`make shard-plan-check SHARDS=20` fails on shard 19, 111 s, and warns EXTRAPOLATION: the committed model was fitted at 32 only). The
part of the wall after the shard phase (the 90-140 s of `gates`, scans, evals queued behind the shards) is not modelled. Do not change `EVIDENCE_SHARDS`
on this: run N = 20 for at least 5 master runs, refit with them (`make shard-model-fit`), and decide on the measured wall, not on this prediction.

## Follow-ups (from the model-extrapolation papers note; NOT done here, out of this task's scope)

1. Record the min and max of the fit's weight sum (and max weight) beside the range of N, and have the guard read them: today only N is guarded, so a
   plan at an in-range N whose shards carry sums outside the fitted sums (a plan packed differently) is not flagged.
2. Floor the wall prediction at max(sum of work / slots actually granted, longest shard) plus a queue term from the 20-runner cap. This changes the
   model form (and the packer's cost function in `evidence-record.sh`), so it needs its own change and a held-out check; section 1 shows why: `a`
   is where the regimes differ and the floor is the physical reason.
3. Date-stamp the fit (`# fitted: <UTC date>` and the run ids) so a refit window can be read off the model file.
