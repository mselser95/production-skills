# CI job count: 165 -> 65 (p174, 2026-12-14)

Finding (2026-12-14-ci-durations-after.md, 45bdab0f): pr.yaml wall ~374 s did not move when the selftest shards got faster; 165 jobs
queue behind the free hosted-runner cap (selftest shards start 3-218 s after the run is created, median 121 s).

## Before: median over the last 5 green master runs (49347917953, 49345248058, 49341163410, 49333146310, 49331298185)
queue = startedAt - run createdAt; run = completedAt - startedAt; setup = start of the job's longest step - job start (checkout, tool installs).
Seconds, median over the family's jobs and the 5 runs; n = jobs per run.

```
family                                          n  queue    run  setup
mutation-modes (host-live-smoke                60    294      7      1
selftests                                      32    121     91     20
mutation-modes (gate-run-cached                22    260     11      2
mutation-modes (lint-parallel                  13    269      7      1
suite inputs (trace the cached rows,            8      3     83      6
mutation-modes (selftest-pool                   5    261      9      2
eval harness (hermetic) (kp                     4     81     62      4
eval harness (hermetic) (lint                   3     95     30      5
fast gates (secret scan, lint, check-fast)      1      3     88     36
image-scan-proof                                1      4     92     25
module-rules                                    1      3     30      9
eval harness (hermetic) (rows)                  1      4     48      4
image-scan-planted                              1      3    104     45
db (plain)                                      1      3     98      9
scaffold                                        1      3     78     34
eval harness (hermetic) (adapters)              1      3     74      4
db (timescale)                                  1     62    104     18
eval harness (hermetic) (rows                   1     35     52      3
eval harness (hermetic) (g                      1      3     54      4
eval harness (hermetic) (extras)                1     76     66      3
eval harness (hermetic) (adapters               1     78     59      4
eval harness (hermetic) (core)                  1     44     89      4
mutation-modes (evidence-cache-ci)              1    260     14      4
mutation-modes (small)                          1    250     11      3
attest (evidence record)                        1    344     30     13
gates                                           1    372      4      1
```

The 102 `mutation-modes` legs (60 host-live-smoke, 22 gate-run-cached, 13 lint-parallel, 5 selftest-pool, 2 single) did 7-14 s of work each,
because the content gate skips a suite whose inputs did not change; each still paid a runner start and queued 250-294 s. They are
62% of the jobs and the whole of the queue tail (`attest` waited 344 s, `gates` 372 s).

## Change
New job `mutation-plan` (1 runner, checkout + the same content gate) emits the matrix of `mutation-modes`
(`scripts/ci-mutation-shard.sh --matrix`): only the legs of a suite whose inputs changed, each the SAME (suite, i, n) slice as before, so no
leg's work grows (worst case, evidence core changed: every leg runs, 104 legs of the same size as before, +2 vs the old hand-listed 102 because
the old `small` leg packed three single-leg suites). No change = one sentinel leg that skips on its own gate and passes (an empty matrix
is a GitHub error, a skipped job is a failure to `gates`). Every leg still re-checks its own gate; no check is lost, a red leg still names
`mutation-modes (<suite> i/n)` and its step. Typical run: 165 -> 65 jobs (32 selftests, 14 eval, 8 suite-inputs, 7 other jobs, plan + 1 sentinel).
Pins: pr-workflow-graph-selftest (mutation-plan/mutation-modes wiring, 5 new mutants), ci-mutation-shard-selftest (generated matrix = plan; 5 `--matrix` cases).
