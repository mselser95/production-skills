# 2026-12-12 CI job budget: selftest re-weigh after the day's speedups

Source: `results.tsv` of every shard artifact of the three green master `pr.yaml` runs 21375bdd, bd565a15 and 4a29474f
(72 artifacts, `duration_ms` of each `selftest:<suite>` line); weight = median of the three, rounded up by
`scripts/selftest-weights.sh --merge`. Three suites without a measured line kept their row.

## Before / after
- Sum of weights 4304 s -> 3597 s; 120 of 171 rows changed.
- Shard plan (24 shards, `evidence-record.sh --shard-plan 24`): max shard weight 150 s, min 149 s (balanced);
  `scripts/tests/evidence-shard-selftest.sh` 114 ok, 0 failed.
- time-budget.tsv: exceptions lowered to the measured value, 9 stale ones deleted (sqlserver, clickhouse, acceptance-audit,
  db-observability, service-elixir, ds-gallery, install-hosts, integration-train-a, monorepo-root-rules), 4 added (single-suite-run-a 71,
  dynamodb 61, integration-train-b 76, select-example 67). The unverified oracle estimate (45) is now measured: 15 s.

## Top changes (seconds)
- bash-portability-selftest.sh 142 -> 61
- sqlserver-selftest.sh 85 -> 18
- monorepo-root-ci-selftest.sh 128 -> 65
- integration-train-a-selftest.sh 120 -> 58
- clickhouse-selftest.sh 84 -> 28
- service-elixir-selftest.sh 93 -> 46
- db-observability-selftest.sh 96 -> 51
- service-node-selftest.sh 114 -> 72
- cassandra-selftest.sh 60 -> 23
- service-java-selftest.sh 128 -> 93
- mysql-selftest.sh 97 -> 65
- install-hosts-selftest.sh 83 -> 52
- eval-power-selftest.sh 2 -> 32
- oracle-selftest.sh 45 -> 15

Step "trace the cached rows" = 649 of 654 s. Per suite (log timestamps): brand-strings 14 s,
gate-hygiene-fitness 22 s, broker-kafka-selftest 541 s, cache-memcached 16 s, infra-terraform 57 s.
One suite (kafka: hundreds of `kafka-check.sh` runs, each a tree of short bash/grep/python processes) is
83 % of the job; sharding by suite cannot split it.

## Fix

`strace -ff` stops the tracee at EVERY syscall and filters in userspace; the filter `trace=%file,%process,
getdents64` kept only a few, but each of the millions of read/write/brk/mmap syscalls of a process-heavy
bash suite still paid two ptrace stops. `--seccomp-bpf` installs the filter in the kernel, so only the
traced syscalls stop. The set of recorded syscalls (and so the read set, the verdict, and the coverage) is
unchanged; only the untraced ones stop costing a context switch. Edit: scripts/suite-inputs-check.sh line 224.

Remaining over-budget jobs (selftests shards, eval core, fast, db, suite-inputs shards 1/2) are listed
above for follow-up; this cycle fixes the worst one only.

## Result

See the commit message / hand-back for the measured CI duration on the head carrying the fix.

## Selftests shards (cycle p17): 8 -> 24

Per-suite cost re-measured from `duration_ms` (results.tsv of the shard artifacts) of the last 3 green master runs
(48990341015, 48985432812, 48977799340): the median of 3 per suite, 163 suites, 4436 s in total (measured with 4 suites at once).
`benchmarks/selftest-weights.tsv` now holds those medians. Model: shard wall = ~30 s setup + ~0.3 x the sum of its suites' seconds
(fitted on run 48990341015). At 8 shards the heaviest shard summed 555 s; LPT at 24 shards sums 185 s, about 86 s of wall time.
`pr.yaml` matrix and both `EVIDENCE_SHARDS` are 24; `pr-workflow-graph-selftest.sh` now reads the count from pr.yaml, so the next
resize edits no test.

Next item (single suites that alone exceed the budget; sharding by suite cannot split them, each needs its own sharding hook):
cassandra-selftest 157 s, bash-portability-selftest 142 s, service-java-selftest 128 s, monorepo-root-ci-selftest 128 s,
integration-train-a-selftest 120 s, service-node-selftest 114 s (borderline: oracle 106, opensearch 102).


## Follow-up: suite-inputs shards 1 and 2 (p15)

Tracer proof (Linux, strace 6.1, `ps-linux-strace:local`, `--network none`): `suite-inputs-check-selftest.sh` 56 ok, 0 failed with
`--seccomp-bpf`. Mutant (the trace set cut to `%process`): 49 FAIL, rc 1, so the tracer bites. Same row (gate-hygiene-fitness) traced with
and without `--seccomp-bpf`: the same 20 syscall names, counts equal to within 0.2 % (kill/wait4/openat, run-to-run noise of a
timing-dependent suite); no syscall class is dropped.

Rebalance: per-suite seconds from the log timestamps of run 48990341015 (shard 0 91 s, 1 131 s, 2 143 s, 3 42 s of trace; round-robin by table
position was the cause). `benchmarks/suite-inputs-shards.tsv` now assigns each traced suite to a shard by measured cost (4 shards of ~103.8 s,
total 415 s); `suite-inputs-ci.sh --shard` follows it (exit 2 for a traced suite without a row, or a row on a shard >= N), and
`scripts/tests/suite-inputs-shards-selftest.sh --mutations` pins that the shards cover every traced suite exactly once (drop, duplicate,
stale, out-of-range row: all RED). No row was removed. Not done: a fifth shard. `pr-workflow-graph-selftest.sh` pins `--shard 2/4`, so the floor
is total/4 = ~104 s of trace + ~10 s of setup; mongo (93 s) alone is the other floor. Real CI durations: see the commit/hand-back.

Finding (not fixed, no retry): run 48992118566 shard 2, `select-example-selftest.sh` under `go build` hit
`strace: ptrace(PTRACE_LISTEN): Input/output error` (a strace race with a multi-threaded tracee); the same suite passed in run 48990341015.
Open question: whether `--seccomp-bpf` (33704536) triggers it. Next step: N=20 runs with and without the flag in the strace image once disk > 60 GB.
## Cycle p18: `fast gates` and `db` (step timings of run 48990341015, master push)

fast (122 s p50): checkout 5, PyYAML 16, gitleaks `go install` 24 (compiles from source every run), actionlint
`go install` 3, `make check-fast` 94 -- of which `make lint` (shellcheck over 853 files, 0 cache hits) is 61 s.
Fix: (1) `actions/cache` of `~/go/bin` keyed by the two pinned versions (restore everywhere, save on master push
only; the install lines stay and run on a miss); (2) the shellcheck verdict cache that scripts/lint-parallel.sh
already has (content-addressed) is restored into `GATE_CACHE_DIR`, `GATE_CACHE=readonly` on a PR (serve, never
store), `on` on a master push, saved by master push only; (3) PyYAML installs `--only-binary` (no sdist build).
No check dropped or reordered; lint still runs shellcheck on every file whose verdict is not cached.

db (timescale 124 s, plain 106 s): checkout 4, PyYAML 12, pre-pull 8 (three images pulled serially), then
`make db-test`: bootstrap test 77 s (211 assertions, mostly intrinsic waits) + scrape test 14 s; the timescale
leg additionally pulled `timescale/timescaledb` cold INSIDE the bootstrap test. Fix: the pre-pull step pulls
all images concurrently and the timescale leg also pre-pulls the timescaledb ref from `db/image.lock`
(same pin, no second copy). Makefile, matrix and the `db-ci-wired.sh` pins untouched.

Measured after: see the hand-back / commit message (filled from the CI run on the head).

## suite inputs shard 2: `strace: ptrace(PTRACE_LISTEN,pid:N,sig:0): Input/output error` (2026-12-12 evening)

Symptom: master `PR` runs on e766e498 (job 150709321978) and c96c48a1 (job 150711538233) failed ONLY shard 2, ONLY the row
`scripts/tests/select-example-selftest.sh`: "exited 1 under strace ... last output `ok events: go vet ./...` then
`strace: ptrace(PTRACE_LISTEN...): Input/output error`". Runs c22be4a2, 8c2e3a7a (same row, same shard) passed: a race, not a
deterministic break. Runner image 20261129.15.1, strace from apt (the log prints no `strace -V`; the job step is
`apt-get install strace`, i.e. the image's distro build).
Cause (from the evidence, not reproduced: no Linux container allowed at this disk level): strace issues PTRACE_LISTEN to
resume a tracee that is in a group-stop; EIO is the kernel saying the tracee is no longer in that state (it was killed or
exited between the stop and the call). The row is the only one running `go build/vet/test` (dozens of threads, SIGURG
preemption signals, exits racing). Until 33704536 (`--seccomp-bpf`) this row ran under plain `strace -ff` for many runs
without the error; every failure is after it. `--seccomp-bpf` makes strace trace only the filtered syscalls and leave the
rest of the thread's stops to the kernel, which widens the window in which a multi-threaded exit meets a group-stop
notification. The strace manual documents `--seccomp-bpf` as requiring `-f` and as changing which stops are reported.
Not proven: that plain mode can never hit the same race (it did not in the runs before the change).
Fix: a per-row column `@plain-strace` in benchmarks/suite-inputs.tsv; the tracer drops `--seccomp-bpf` for a row that
declares it (scripts/suite-inputs-check.sh); the cache recorder and the CI planner ignore the column (it is no pathspec).
Only select-example-selftest declares it; the other rows (kafka 541 s -> 101 s on shard 0) keep the filter.
No retry anywhere. Proof: suite-inputs-check-selftest cases bpf_default_row / plain_strace_row.

---

## p50 follow-up: `fast gates (secret scan, lint, check-fast)` (2026-12-12, p50)

## Before (last 3 completed master push runs, one `gh run view --job` each)

| run | check-fast step | secret scan | whole job (steps) |
|---|---|---|---|
| 49028103331 | 125 s | 13 s | about 150 s |
| 49028016707 | 84 s | 7 s | about 105 s |
| 49027264393 | 122 s | 12 s | about 145 s |

Per gate inside check-fast (run 49028103331, from the log timestamps):

1. `shell-correctness` (make lint): **82 s**, `lint: cache on: 0 hit(s), 873 run`. 66% of check-fast.
2. the other 28 gates, serial: about 40 s (`gate-hygiene` 8, `gates-are-driven*` 9 together, `undefined-helper` 4, `template-version` 2, ...).
3. gitleaks detect over the history + secret-rules selftest + skill-weight + actionlint: 13+2+2+1 s, single-threaded, not CPU-bound.

## Root cause of sink 1

The shellcheck verdict cache (added by f2df7fb9/981f6bab) was never saved. The cache steps pointed at
`<temp>/gate-cache`, but `make lint` runs as a gate of `scripts/evidence-record.sh`, whose clean start gives a gate only the
`run-once.sh` ALLOW list (GATE_CACHE_DIR is `ALLOW_EXTRA`: never reaches a gate). lint-parallel.sh therefore wrote to
`$XDG_CACHE_HOME/gate-run-cached/<repo>-<hash>/shellcheck`, and every master push logged
`Path Validation Error ... no cache is being saved` / `Cache not found for input keys: lint-cache-v1-...`. So "warm" never existed.

## Fixes (pr.yaml, `fast` job only; no gate dropped, graph shape unchanged so pr-workflow-graph-selftest holds)

1. The cache steps now cover `<temp>/xdg-cache` and the check-fast step sets `XDG_CACHE_HOME` to it (on the ALLOW list), so the
   gate really reads and the master push really saves its verdicts.
2. A PRIMER step right after the cache restore runs `scripts/lint-parallel.sh` in the background (setsid) while the
   non-CPU steps (gitleaks, secret-rules selftest, skill-weight, actionlint) run; the check-fast step `tail --pid`-waits for it,
   prints what it did, and the `shell-correctness` gate then serves the verdicts (each hit is verified against its key). The
   primer's exit is ignored; the gate is still the only verdict and still runs once, as gate 2 of check-fast.

Every check still runs exactly once: shellcheck = gate `shell-correctness` of `make check-fast` in job `fast` (the primer only
fills the content-keyed cache, it records no evidence line); gitleaks/selftest/actionlint steps are unchanged.

## Not changed on purpose

`lint-parallel.sh` keys any file that can source another on a digest of the whole tree (soundness), so on a commit that touches
anything those files re-run; only the non-sourcing files are hits on a changed tree, and an unchanged tree is 100%.
The primer is what removes the other part from the critical path. The recorder's serial gate loop and the attest graph
({selftests, fast}, pinned by pr-workflow-graph-selftest) are untouched.

## After (master push runs, measured from the job steps)

| run | cache | check-fast | whole job | notes |
|---|---|---|---|---|
| 49033224658 (4ed9f141) | cold (first save) | 100 s | 143 s | primer 878 run in 95 s; gate `878 hit(s), 0 run` (2 s); cache saved |
| 49033545518 (1312489c) | warm | 87 s | 138 s | primer `565 hit(s), 315 run` in 41 s of wait; gate `880 hit(s), 0 run` |

NOT UNDER 120 s. The cache and primer work as designed (the gate is a 2-3 s pure hit, every file served once), but the job is
CPU-bound: the runner is a 2-vCPU `ubuntu-latest` (private repo), the 315 files that `source` something are re-run on any tree
change (their key is the whole-tree digest, deliberately), and the non-lint gates (about 45 s serial) plus gitleaks (13-29 s)
cannot overlap with the lint gate because it is the 2nd gate of the recorder. Core-seconds: about 29 gitleaks + 7 selftest + 45
gates + about 160 shellcheck (2 cores) = about 250, so about 125 s wall is the floor without removing work.
Next steps that would remove work, each needing its own change (not done here): (a) a narrower digest for sourcing files
(the files they can reach, not the whole tree), (b) run the shell-correctness gate last in the recorder so the primer overlaps
the 45 s of gates (PRE_IDS order is pinned), (c) a 4-vCPU runner for this job, (d) a separate `lint` job that `fast` needs
(pr-workflow-graph-selftest pins attest.needs and the fast-lines flow, so it needs a coordinated selftest change).

## Correction (2026-12-12, run on cbbfba6f): the `--seccomp-bpf` hypothesis above is REFUTED
select-example-selftest already carried `@plain-strace` (no `--seccomp-bpf`) on cbbfba6f and still died:
`FAIL scripts/tests/select-example-selftest.sh: the suite exited 1 under strace ... go build ./... | strace:
ptrace(PTRACE_LISTEN,pid:7301,sig:0): Input/output error`. Plain `strace -ff` hits the same EIO on `go build` (a
multi-threaded tracee, the known strace group-stop race), so the filter was never the cause. More strace flags are not the
next step. No retry.
Mechanism now: row column `@untraceable:<YYYY-MM-DD>:<reason>` (date mandatory, <= 2026-12-26, FAIL once past, refused
without date or reason). scripts/suite-inputs-check.sh does not trace that row, prints `UNTRACED <suite> until <date>:
<reason>`, and keeps its declared inputs (cache key, pre-push guard); the CI planner and the cache recorder ignore the column.
`@plain-strace` stays (cheap, no other row uses it today).
Next step before 2026-12-26: trace select-example-selftest with its Go build cache pre-warmed (so `go build` forks no
compile fan-out under the tracer), or under another tracer (`bpftrace` or fanotify-based file-access logging), then drop
the flag.

Mutation: deleting the select-example exception row makes time-budget-check FAIL (1 failure); restored, 0 failures.

## suite inputs: TRACE-FAULT and `@warm-go` (cycle p95, 2026-12-14)

Measured in a Linux container (alpine, strace 7.2, `--cpus 2`, 4 concurrent workers, no network, 20 traced runs per cell):
select-example before: 1/20 `ptrace(PTRACE_LISTEN): Input/output error` (plus 4 failures of a timing-sensitive `go test`
under load, TestRun_DividesThroughputByTheFullOfferedWindow, not the tracer); after `@warm-go`: 0/20 PTRACE_LISTEN (1 run failed on that same timing test). coverage-ratchet:
0/20 before and 0/20 after, so `@warm-go` is NOT declared there (no evidence it matters). A synthetic go-only loop never reproduced it (0/180). Cause (strace source reading, not proven here): strace
resumes a thread in an initial group-stop with PTRACE_LISTEN; if exit_group kills the thread first, the kernel answers EIO and strace
aborts. No strace option avoids it (`-b execve` detaches every exec; fanotify cannot see failed lookups and needs root).
Rule: `@warm-go` (select-example only) lowers the odds; the tracer's own fault is a distinct outcome, `TRACE-FAULT`, not a pass and
not a suite failure; the job FAILs on the 3rd in a row for one row (ledger benchmarks/suite-inputs-faults.tsv, by hand) and on any other
non-zero exit as before. No re-run inside the job: a retry would hide the rate. Cases trace_fault_* in suite-inputs-check-selftest.sh;
mutations (silent TRACE-FAULT; bound 2 -> 99) go RED.
