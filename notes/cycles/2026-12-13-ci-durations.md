# CI durations: the owner's rule "every CI job under 2 minutes" (2026-12-13)

Measured: `make ci-durations ARGS='-n 40'` (`scripts/ci-duration-report.py`) over the last 40 completed master `pr.yaml`
runs (push events; cancelled runs left out). One API call for the run list and one per run for its jobs, cached on disk by
run id (`~/.cache/ci-durations`), so a rerun costs 1-3 calls. A duration is `completed_at - started_at` of a job that
concluded success (a job that failed early or was skipped would pull the percentiles down for a reason that is not
speed). Percentiles are nearest-rank. Flags: **OVER-BUDGET** is p90 > 120 s; **TREND-UP** is the median of a job's last 10
samples more than 10% and 5 s above the median of the previous 10 (a median because a cache hit/miss job is bimodal and a
mean chases the mix: a first version on means flagged 30 `mutation-modes` shards that a two-run shift of the window
un-flagged). The critical path is the longest chain through the `needs:` edges of `.github/workflows/pr.yaml`, a matrix
weighing as its slowest shard, judged on the runs where every job of the graph ran.

These are GitHub-hosted runner seconds on real master runs: the budget evidence (local seconds under load are not).

## Per workflow job (a matrix is its slowest shard in each run)

```
job             runs    p50    p90    max  flags
selftests         38    173    192    205  OVER-BUDGET(p90>120s)
suite-inputs      40    118    135    142  OVER-BUDGET(p90>120s) TREND-UP(118s->130s)
db                38    112    124    139  OVER-BUDGET(p90>120s)
fast              35     85    106    134  
eval              40     90     99    106  
scaffold          33     82     96     98  
mutation-modes    40     18     81    171  
module-rules      38     40     45     47  
attest            22     37     42     42  
gates             20      3      4      5  
```

## Critical path

```
critical path over 20 complete runs: p50 218s, p90 230s, max 249s
latest such run's chain (229s): selftests -> attest -> gates
```

The serial chain `selftests -> attest -> gates` is the wall clock of a run. The selftests shards set it (p90 192 s), so
speeding up the 37 s `attest` or the 4 s `gates` does nothing until the selftests shards are under budget.

## Per job name, flagged only (matrix shards of the three over-budget jobs, plus two rising)

```
job                                                 runs    p50    p90    max  flags
selftests (shard 2)                                   38    136    189    196  OVER-BUDGET(p90>120s)
selftests (shard 1)                                   36    163    187    196  OVER-BUDGET(p90>120s)
selftests (shard 0)                                   38    142    169    174  OVER-BUDGET(p90>120s)
selftests (shard 5)                                   38    135    155    157  OVER-BUDGET(p90>120s)
selftests (shard 21)                                  35    121    150    168  OVER-BUDGET(p90>120s)
selftests (shard 12)                                  28    119    146    147  OVER-BUDGET(p90>120s)
selftests (shard 8)                                   38    131    146    165  OVER-BUDGET(p90>120s)
selftests (shard 3)                                   38    117    140    145  OVER-BUDGET(p90>120s)
selftests (shard 14)                                  37    115    137    170  OVER-BUDGET(p90>120s)
selftests (shard 17)                                  38    117    136    142  OVER-BUDGET(p90>120s)
suite inputs (trace the cached rows, shard 3 of 4)    40    111    135    142  OVER-BUDGET(p90>120s) TREND-UP(109s->130s)
selftests (shard 10)                                  38    107    131    139  OVER-BUDGET(p90>120s)
selftests (shard 11)                                  38    119    129    141  OVER-BUDGET(p90>120s)
selftests (shard 16)                                  38    114    128    134  OVER-BUDGET(p90>120s)
selftests (shard 6)                                   38    117    128    133  OVER-BUDGET(p90>120s)
selftests (shard 13)                                  38    104    125    129  OVER-BUDGET(p90>120s)
suite inputs (trace the cached rows, shard 1 of 4)    40    101    124    129  OVER-BUDGET(p90>120s)
db (timescale)                                        38    110    121    124  OVER-BUDGET(p90>120s)
selftests (shard 23)                                  38     90    113    120  TREND-UP(88s->100s)
selftests (shard 9)                                   38     81     99    111  TREND-UP(74s->88s)
```

## Over budget (p90 > 120 s): the next items

1. `selftests` (matrix of 24 shards): 15 shards over budget, worst shard 2 (189 s), shard 1 (187 s), shard 0 (169 s), shard 5 (155 s); slowest single run
   205 s. The shards are unbalanced (shards 0-2 carry the weight, shard 9 and 23 are at 99 s and 113 s): rebalance from
   `selftest-weights.tsv` and/or raise `EVIDENCE_SHARDS`. This job heads the critical path, so it is the first item.
2. `suite-inputs` (4 shards): shard 3 (p90 135 s, and rising 109 s -> 130 s) and shard 1 (124 s) are over; shard 0 is
   115 s and shard 2 is 53 s, so the split is uneven: rebalance.
3. `db (timescale)`: p90 121 s, one second over (max 124 s); `db (plain)` p90 113 s. On the line.

Under budget but close, to watch: `fast gates` p90 106 s (max 134 s), `suite inputs` shard 0 at 115 s, `eval harness`
p90 99 s, `scaffold` 96 s. Total over-budget job names: 18 of the matrix shards and `db (timescale)` (names above).

## Not proven

- Queue time (created to started) is not in these numbers: a job can wait for a runner and still read as under budget.
- Failed and cancelled jobs are excluded; `attest` (22 samples) and `gates` (20) run only when their needs are green, so
  their percentiles rest on those few.
- 40 runs is under a day of master traffic and the window moves with every push; reread with `-n 100` before sizing a
  rebalance.
