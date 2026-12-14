# CI durations after p168 (32 shards kept), 2026-12-14

Landed as a52fbb97 (selftests stay at 32 shards; 82 weights re-measured, kotlin split a/b/c, time-budget rows).
Source: `gh run view <id> --json createdAt,updatedAt,jobs`. Queue wait = job startedAt - run createdAt (includes `needs` waits for dependent jobs).

| run | head | workflow wall (created -> completed) | jobs | max start offset | median start offset | selftests shard queue min/med/max | shard duration max / p90 / median |
|---|---|---|---|---|---|---|---|
| 49345248058 | a52fbb97 (this landing) | 374 s | 165 | 369 s (`gates`, a dependent job) | 261 s | 3 / 121 / 218 s | 134 / 114 / 91 s |
| 49341163410 | 066982a5 (master before) | 376 s | 165 | 372 s (`gates`, a dependent job) | 246 s | 3 / 145 / 206 s | 160 / 130 / 89 s |

Reading: the shard max fell 160 -> 134 s and p90 130 -> 114 s, but the whole workflow did not move (376 -> 374 s). Jobs are
queueing: with 165 jobs per run, the selftests shards of the first-wave start 121 s (median) and up to 218 s after the run was
created, i.e. runner concurrency, not shard length, sets the wall time. More shards would add jobs to that queue, so the
50-shard variant is not justified until it is measured on a run with the same job count.
Not measured: the next green master run after a52fbb97 did not exist when this was written; a second sample on the new head should be added.
