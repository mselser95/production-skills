# pr.yaml critical path (p187), 2026-12-14

Source: the five newest green master runs of pr.yaml, job `startedAt`/`completedAt` (the API gives no per-job `createdAt`, so queue time
is read as "started late relative to the first job of the run"; t=0 is the first job start). `needs:` edges from pr.yaml.

## Per run: which chain ends last

| run | wall s | jobs | runner-seconds | max concurrency | last shard start -> end | attest start -> end | gates |
|---|---|---|---|---|---|---|---|
| 49367760705 | 354 | 93 | 6030 | 20 | s4: 189 -> 320 | 323 -> 350 (27 s) | 352 -> 354 |
| 49375281683 | 322 | 65 | 4955 | 20 | s14: 193 -> 280 (s9/s29 end 290) | 295 -> 318 (23 s) | 319 -> 322 |
| 49377985512 | 356 | 93 | 5855 | 20 | s0: 198 -> ~278; mutation-modes leg ends 350 | 281 -> 307 | 353 -> 356 |
| 49379023342 | 333 | 93 | 5957 | 20 | ~202 -> 296; mutation-modes ends 327 | 298 -> 321 (23 s) | 329 -> 333 |
| 49379282251 | 362 | 65 | 5052 | 20 | s27: 198 -> 313 (s30 ends 318) | 322 -> 356 (34 s) | 359 -> 362 |

Chain, every run: last selftests shard (queued 170-200 s, then 80-133 s of run) -> `attest` (23-34 s) -> `gates` (3 s).
On the 93-job runs a `mutation-modes` leg (queued 200-290 s, run 40-78 s) is the tie for last.

## Queue vs run vs setup (of the critical shard)

* Queue: the last shard starts 185-200 s in. The runner cap is 20 (max concurrency is 20 in all five runs); the 32 shards plus
  8 `suite-inputs`, 14 `eval`, 2 `db`, 2 `image-scan`, `scaffold`, `module-rules` and `fast` all ask at t=0.
  Only 7 shards start in the first second; 13 of the 20 slots go to jobs that are NOT on the longest chain.
* Run: 57-133 s per shard (mean ~91). Of that, ~20 s is setup (checkout 3, setup-go 7, pip/uv/shellcheck/pnpm/actionlint/gitleaks/cache ~10),
  the rest is the suites. 32 x 20 s = ~650 runner-seconds of setup per run (~32 s of wall at cap 20).
* Wall is runner-second bound: 5000-6000 runner-seconds / 20 = 250-300 s, average concurrency 14-18, plus an unavoidable tail
  (attest 25 s + gates 3 s) that runs at concurrency 1.

## Levers (estimated)

1. Chain jobs first (APPLIED). The non-chain jobs (~1800 runner-seconds queued behind fast: eval 800, suite-inputs 560, image-scan 180, scaffold ~120,
   module-rules ~40) take 13 of the 20 slots at t=0 and push 25 of the 32 shards back; the last shard then starts ~190 s in and
   the 28 s tail sits behind it. `needs: [fast]` on those six jobs (not `db`: db-ci-wired forbids a `needs` key there) (no `if`: the graph selftest forbids one on a required job, so a red `fast` skips them and `gates` is red anyway) queues them ~100 s later, behind the
   shards (queues are roughly first-come). Estimated saving 30-60 s (the last shard starts ~100 s earlier; the non-chain jobs
   finish by ~250 s anyway). Cost: the non-chain jobs report ~100 s later; they are not slower.
2. Setup per shard, ~20 s x 32 = 650 runner-seconds (~30 s of wall at cap 20). Not applied: the steps are sha-pinned verified
   downloads; the safe route is one prebuilt tool-cache artifact restored in one step, or fewer shards (32 -> 24 saves ~160
   runner-seconds, costs balance). Estimated 10-30 s.
3. `attest` streaming (23-34 s on the tail at concurrency 1): the record needs every shard manifest, so it cannot start early;
   what can move is its own setup (checkout depth 0 5 s, pip 3 s, install.sh 3 s) into a job that runs while the shards run
   and hands the result over. Estimated 8-10 s. Not applied.

Not proven here: the queue split is inferred from start times (no job `createdAt`); the saving of lever 1 is measured below once two
master runs are on the change.

## Lever 2 measured and partly applied (p194)

Setup steps per selftests shard, mean of 96 shard-runs (master runs 49394422047, 49398848855, 49409031125), seconds:
set up job 1.5, checkout (depth 0) 3.2, setup-node 1.2, pip PyYAML 1.7, pip uv 1.3, shellcheck 0.4, pnpm 0.8, **setup-go 6.9**, Go build-cache restore 2.0,
actionlint 0.2, gitleaks 0.2, gate-cache restore 0.5: ~19.9 s in all. Applied: (a) the two pip runs are one run over both hash-pinned files
(`--require-hashes` unchanged); (b) the Go toolchain tree is restored from `actions/cache/restore` (key = exact Go release read from go.mod, no
restore-keys) and saved by shard 0 of a master push only; setup-go still runs and finds it in the tool cache instead of downloading it (~7 s -> ~1-2 s on a hit).
pr-workflow-graph-selftest pins the new pair (4 mutants). NOT cut: checkout depth 0 (the cache-aware shard plan reads the base sha and some suites read
history), setup-node (web-e2e can land on any shard), the sha256-pinned downloads (0.2-0.8 s, verified every run, left as they were).
The first master push after this saves the toolchain; the second is the first hit.
