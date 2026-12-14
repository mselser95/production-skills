# CI durations after the 2026-12-14 work: before / after (rule: every CI job under 2 minutes)

Before: `notes/cycles/2026-12-13-ci-durations.md` (last 40 master runs of 2026-12-13, 4-shard suite-inputs, 24 selftest shards).
After: the green master `pr.yaml` runs that contain 7c81d965 (the weights retune, the last of the day's changes:
train 8416ba9b, suite-inputs 8 shards 15551ced, grype pin 1336c4c8, gitleaks/actionlint binaries 48cc5f12, retune 7c81d965):

| run id | head | note |
|---|---|---|
| 49296648984 | 7c81d965 | the retune itself |
| 49300443120 | df177f8d | |
| 49304603025 | f62e129b | contains the kotlin split (p147) |
| 49304714564 | 7ca42ce9 | contains the kotlin split (p147) |

Only 3 runs are strictly after 7c81d965 and the 60 minute wait ended with those; the run of 7c81d965 is counted because the
retune is in it. With n = 4 the p90 is the max. Treat the percentiles as a first read, not a settled one.

Reproduce (0 API calls from the cache; the same table comes out byte for byte):

```
make ci-durations ARGS='-n 14 --since-run 49296648984 --green-only'
```

`--since-run` and `--green-only` are new in the commit that carries this note (selftest cases and two mutations).

## Before / after, per workflow job (a matrix is its slowest shard in each run), seconds

| job | before p50 / p90 / max | after p50 / p90 / max | over 120 s now |
|---|---|---|---|
| selftests (24 -> 32 shards) | 173 / 192 / 205 | 143 / 154 / 154 | yes (p90 154) |
| suite-inputs (4 -> 8 shards) | 118 / 135 / 142 | 144 / 154 / 154 | yes (p90 154), worse |
| db (timescale) | 110 / 121 / 124 | 217 / 243 / 243 | yes, much worse |
| db (plain) | - / 113 / - | 164 / 241 / 241 | yes, much worse |
| db (the job = slower leg) | 112 / 124 / 139 | 217 / 243 / 243 | yes |
| image-scan-proof | 83 / 211 / 211 (8 runs 05:00-08:13Z, before the grype pin; not in the 12-13 note) | 74 / 76 / 76 | no |
| image-scan-planted | 114 / 174 / 174 (same 8 runs) | 94 / 97 / 97 | no |
| scaffold | 82 / 96 / 98 | 86 / 105 / 105 | no |
| fast | 85 / 106 / 134 | 91 / 104 / 104 | no |
| eval | 90 / 99 / 106 | 91 / 93 / 93 | no |
| mutation-modes | 18 / 81 / 171 | 16 / 70 / 70 | no |
| module-rules | 40 / 45 / 47 | 25 / 30 / 30 | no |
| attest | 37 / 42 / 42 | 26 / 34 / 34 | no |
| gates | 3 / 4 / 5 | 3 / 3 / 3 | no |
| critical path | 218 / 230 / 249 | 217 / 243 / 243 | |

Selftests shards: max per run 129, 143, 154, 148 s (shards 19, 19, 29, 18); a single shard's p90 is its max here (n = 4):
shard 29 154, shard 18 148, shard 19 143, shard 3 124, then 22 shards at 120 s or less. The slowest shard changes from run
to run (19, 19, 29, 18), so this is variance across equal-weight shards, not one bad shard. Step time of the worst shard 106
-133 s, plus ~25 s of job setup (checkout, Go toolchain, cache restore) on every shard.

Suite-inputs shards (8): shard 1 is 144 / 154 / 154 (runs: 147, 154, 102, 144 s); every other shard is at most 108 s
(shard 7 108, shard 0 100, shard 6 99, shard 2 and 3 96).

The critical path now reads `db` alone: the `db` job has no `needs:` and is the longest thing in the run, so the
`selftests -> attest -> gates` chain (about 143 + 26 + 3 = 172 s at the p50s, 154 + 34 + 3 = 191 s at the p90s; a sum of
percentiles, not a measured chain) is second. The 12-13 critical path (218 / 230) was that chain; selftests got faster and
`db` took its place.

## Jobs still over 120 s, and the next step for each

1. **db (timescale) 217 s p50, db (plain) 164 s p50 (was 110 / 112): a regression, not a floor.** Both legs spend
   almost all of it in one step, `make db-test` -> `db-bootstrap-test.sh` (run 49300443120: plain 231 s of 241, timescale
   226 s of 243). Over the cached master runs of 12-14 (`~/.cache/ci-durations`), db was 81-139 s on every run up to
   9eb12498 (08:01Z) and 179-257 s on every run from 15551ced (08:13Z) on (every cached run). 15551ced is the one change that touches the db
   step: `db-bootstrap-test.sh`, the data-directory password scan rewritten as one `grep -rlF` per password in parallel
   (the commit "wip p118"). The locally measured saving (24 s of 72) did not reproduce on the runner; the CI numbers say the
   step got about 2x slower. NEXT: revert that hunk of `db-bootstrap-test.sh` on a branch, push it, and read the next
   two master runs of `db`; if the step does not return to ~100 s, bisect inside that script with a per-step timing line
   (the step log has none today, the job reports one 220 s step). Not proven: that this hunk is the cause (the evidence is
   the coincidence in time, 15 runs after it all slow, and that no other db-related file changed); a runner-image change in the
   same hour would look the same, but `fast`, `eval` and `scaffold` did not move.
2. **suite-inputs shard 1: 144 s p50.** The shard holds one suite, `_shared/probes/acceptance-audit-selftest.sh`, planned at
   80.3 s (`benchmarks/suite-inputs-shards.tsv`; one sample in `suite-inputs-samples.tsv`) and measured at 102-154 s in the
   four runs. Rebalancing cannot help: one suite is its own floor. NEXT: (a) re-sample that suite from these four run logs
   (`scripts/suite-inputs-plan.py samples LOG...`) so the plan stops treating it as 80 s, and (b) split or speed the traced
   suite itself (what it spends under the tracer: its own steps, or the cost of strace on a heavy fork tree) so the shard
   floor drops below ~100 s.
3. **selftests: shard max 143-154 s, 4 shards at or over 120 s in the worst run.** The floor is the sum of one shard's
   suites (step 106-133 s) plus ~25 s setup, and the heaviest single suites are `_shared/probes/single-suite-run-a-selftest.sh`
   (weight 110), `scripts/tests/eval-power-selftest.sh` (86), `service-python-gates-selftest.sh` (76),
   `monorepo-root-tail-selftest.sh` (74), `opensearch-selftest.sh` (74) in `benchmarks/selftest-weights.tsv`. NEXT: the worst
   shard is a different one each run (19, 19, 29, 18), so the plan is balanced and the variance is the runner's; the
   remaining lever is the 110 s suite (`single-suite-run-a-selftest.sh`: a shard with that suite cannot go below 110 + 25 s,
   so make it faster or split it) and then the 86 s and 76 s ones. Raising shards past 32 only moves the floor to
   those suites. Reread with the p90 over 10+ runs before more work here.

Under 120 s but close: `scaffold` p90 105 s, `fast gates` 104 s, `suite inputs` shard 7 108 s.

## What `make ci-durations` lacked

The flagged-only table (the one in the 12-13 note) listed a job only when it was over budget or trending up, so
`db (timescale)` at 110 s sat in the report one day and vanished the next. Now `--flagged-only` always also lists the
watched names `db (` and `image-scan` (`WATCH` in `scripts/ci-duration-report.py`; `--watch SUBSTR` overrides), so their
distance to the line is read every time. Selftest cases: the default watch lists `db (timescale)` under budget; `--watch`
lists and un-lists a name; `--since-run` / `--green-only` cut runs by id and conclusion. Mutations `watch`, `since`, `green`
turn those cases RED (12 of 12 mutations RED). Baseline row `ci-duration-report-selftest.sh` 34 -> 41.

## Not proven

- n = 4 runs. A p90 of 154 s is the max of four; the 12-13 numbers rest on 40 runs. The comparison is of a small window
  against a large one.
- That the db slowdown comes from the grep change (see item 1): coincidence plus no other candidate, no bisect run.
- Two of the four runs contain the kotlin split, which moves selftests shard membership; nothing here separates its effect.
- Queue time is not in these numbers.
