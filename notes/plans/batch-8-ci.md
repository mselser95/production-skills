# Batch 8: the CI phase. Every check under 15 s, PR CI under 60 s, results cached by content

Base: master 6fcd94b9. This is a plan and nothing in it is implemented yet. `python3 scripts/plan-dag.py
notes/plans/batch-8-ci.json` gives `OK tasks=10 waves=4 max_width=5`. The critical path by estimate is
T-cache-ci-mode -> T-split-monorepo-root -> T-wire-ci -> T-proof-run.

Sources:
- `notes/ci-profile-2026-11-27.md`, `selftest-cost-and-cache-recon.md`, `s16-gate-cache-integration-recon.md`,
  `s18-selftest-runtime-recon.md` and `swarm-orchestration-adopted.md`.
- PR #78, run 47522054357, attempt 2. Its job and step timings came from the jobs API. Its per-suite durations
  came from the `shard-0..7` artifacts, `results.tsv` column 5.
- One local measurement, described under "Measured for this plan" below.

The repository is PUBLIC. Standard runners therefore have 4 vCPU and 16 GB, and the concurrency cap is 20 jobs.
The current workflow already uses 18 jobs.

## 1. Cost model: where the 331 s go

**Critical path.** The run takes 331 s along this chain:

`selftests (shard 3)` 286 s (starts at +2 s) -> `attest` 33 s (starts at +291 s) -> `gates` 3 s (starts at +326 s).

Every other job finishes inside shard 3's shadow:

| Job | Wall time |
|---|---|
| `fast` | 94 s |
| `eval` legs | 67 / 66 / 42 / 18 s |
| `scaffold` | 58 s |
| `db` | 6 / 5 s |

**Setup overhead per job**, taken as the job's wall time minus its main step:
- Selftest shards: 27–36 s. That is checkout with `fetch-depth: 0` (2–4 s), setup-node (about 3 s), the step
  "python + PyYAML + uv requirements" (10–14 s, a pip install), the pinned shellcheck download, setup-go (5–8 s)
  and the Go cache restore (about 2 s).
- `fast`: about 32 s on top of its work. The secret-scan step is 19 s, and most of that is
  `go install gitleaks` building from source on every run, not the scan itself.
- `attest`: 28 s of its 33 s is setup. PyYAML alone is 15 s and checkout is 5 s; the evidence record itself is 5 s.
- Across the 18 jobs, about 350 s of runner time per run goes to reinstalling the same pinned tools.

**Heaviest suites.** There are 93 suites. Their durations sum to 1767 s, measured inside the CI pools, so
contention is included:
- 31 suites take 15 s or more and account for 1536 s.
- The other 62 suites take 231 s together.
- The top of the list: `monorepo-root-ci` 252 s, `monorepo-root-matrix` 100, `db-observability` 90,
  `ds-gallery` 70, `monorepo-root-rules` 70, `monorepo-root-tail` 68, `integration-train-a` 68,
  `lint-parallel` 57, `acceptance-audit` 54, `ds-ui` 46, `install-hosts` 45, `integration-train-c` 45,
  `integration-train-b` 43, `install-hosts-smoke` 41, `shard` 41.

**Why shard 3 takes 286 s.** Shard 3 is `monorepo-root-ci` alone (252 s) plus small suites packed around it.
- The LPT plan sized that suite from `benchmarks/selftest-weights.tsv`, which says 64 s.
- In this run the suite took 252 s inside a pool of up to 4 concurrent suites on 4 vCPU. The shard's suites sum to
  403 s, against a 257 s step.
- Measured alone (below), the suite takes 108 s on 2 CPUs. It has 350 cases. No gap between consecutive output
  lines exceeds 4 s, so the time is spread evenly across cases and no single case dominates.

So there are three causes:
1. One suite is 7x the per-check budget even when it runs alone.
2. Pool contention makes it 2.3x slower again.
3. Its weight row is stale (64 s), so the packer could not compensate.

A case-level split fixes all three. A smarter packer cannot fix the first.

**Measured for this plan.** I ran `scripts/tests/monorepo-root-ci-selftest.sh` from a `git archive` of master in
`ps-ci:26.04` with `--cpus 2 --memory 8g -u 1000`. It printed `350 ok, 0 failed, 0 skipped` in 108 s. Nothing else
was run.

**Floor with the current structure.** Suppose the test work were zero. The chain is still about 29 s of shard setup,
plus 33 s of attest, plus 3 s of gates, plus about 10 s of scheduling gaps: roughly 75 s. Setup cost alone breaks the
60 s target. Cutting setup is necessary, not optional.

## 2. Design to reach under 60 s

### 2a. A content-keyed cache in CI (reuse `scripts/gate-run-cached.sh`)

What exists:
- The wrapper's key (v5) covers: the name, the argv, the meta and content of every input, the tool versions, bash,
  `uname` and the wrapper's own hash.
- It has a `verify` mode that re-runs on a hit and fails with `CACHE LIE`.
- It is wired for ONE suite, and only for local runs. `evidence-record.sh` refuses the cache whenever
  `EVIDENCE_RUN_ID`, `CI` or `GITHUB_ACTIONS` is set, or the call is nested in a gate. That refusal is today the
  only thing keeping the cache out of recorded evidence.

The design opens CI to the cache in a controlled way:

- **Which mode runs where:**
  - Pull requests: `GATE_CACHE=readonly` plus an explicit `GATE_CACHE_CI=1`. They serve hits and never store.
  - Pushes to master: `GATE_CACHE=verify`. Every hit is re-executed, a `CACHE LIE` fails master, and the green
    results are saved.
  - Unset, or any other combination under CI: unchanged. Always execute.
- **How a hit is recorded:** as an `attested` line with `attested_from: cache:<key>`, never as an `executed` line.
  - `--attest` already counts executed and attested separately.
  - `gates` prints both counts, so a run that executed nothing is visible as such.
  - A miss runs the real suite through `run-once.sh`, exactly as today.
- **The key** is the hash of the suite's declared inputs in `benchmarks/suite-inputs.tsv`, plus the wrapper's
  existing sections.
  - The defaults are conservative: the suite file, its subject scripts, its fixtures dir, `scripts/run-once.sh`,
    `scripts/evidence-record.sh` and `scripts/lib/**`.
  - A suite whose real input set is "most of the repo" gets broad pathspecs. For it the cache pays off only on
    PRs that touch none of them, and we accept that.
- **Storage:** `actions/cache`.
  - The key is `gate-cache-v1-<os>-<sha>` and restore-keys is `gate-cache-v1-<os>-`.
  - Only master pushes save, after a green verify run.
  - A restored bundle that is stale cannot produce a wrong hit, because each ENTRY is content-keyed. The bundle key
    only sets the hit rate.
  - Fork PRs cannot write to the base branch's cache scope.
- **check-fast gates go through the same wrapper**, with whole-scope inputs (every file the gate scans).
  - Lint is the exception: it is keyed on the WHOLE set of tracked `*.sh` plus `.shellcheckrc` plus the pinned
    version, never per file. The Makefile's "NO CACHE" comment rejected per-file prediction of what shellcheck
    sources. A whole-set key needs no such prediction: it hits only when no shell file changed at all.
- **Eval legs and scaffold** use the same wrapper. Their inputs are `benchmarks/eval/**` plus the skills they read,
  and `prod-new/template/**` plus the scaffold scripts.

**How "never a hit on changed inputs" is proven, in three layers:**

1. **The key is sound for what is declared.** `gate-run-cached-selftest.sh --mutations` already removes each key
   section and goes RED. T-cache-ci-mode adds CI-mode mutants:
   - a hit recorded as `executed`;
   - readonly mode storing an entry;
   - verify mode not re-running on a hit;
   - an unset `GATE_CACHE` under CI serving a hit.
2. **The declaration is complete.** This is new: T-inputs-trace runs each suite once under
   `strace -f -e trace=openat,execve` in `ps-ci` and fails if any repo file it reads is outside its declared
   pathspecs.
   - Its mutant deletes one traced input from a row, and the check must go RED.
   - If strace is absent the check exits 2. It never passes.
3. **The truth is re-established continuously.**
   - Master runs in `verify`, so an undeclared input surfaces as a red master on the first push after the change.
   - The weekly tier runs everything uncached (`GATE_CACHE=off`). That tier only re-proves freshness; it never
     replaces a PR gate.

### 2b. What gets split, so that every check is 15 s or less

The basis is the isolated 2-CPU duration recorded in the weights.
- **Budget gate (T-budget).** Every weight row must be 15 s or less, unless the suite is listed in a dated
  over-budget ledger.
  - A ledger row whose suite now weighs 15 s or less is stale and fails the gate. The ledger can only shrink.
  - The gate is deterministic: a pure function of the tree, not of runner timing.
  - A CI signal (advisory) flags any suite whose CI duration is more than 2x its weight, which catches the next
    stale 64-vs-252 s row.
- **Case-level splits** follow the precedent of `integration-train-a/b/c` and `single-suite-run-a/b/c`: one shared
  lib plus N part files. Each part is under 15 s.
  - `monorepo-root-{ci,matrix,rules,tail}` (about 108 / 100 / 70 / 68 s) become about 26 parts.
  - `db-observability`, `ds-gallery` and `ds-ui` are split.
  - `integration-train-*`, `lint-parallel`, `acceptance-audit`, `install-hosts*` and `shard` are split.
  - The 15–40 s tail (roughly 15 suites) stays in the ledger, named, and shrinks in later batches.
- **Eval legs** `rows` and `adapters` (62 / 59 s) become parts of 15 s or less (`benchmarks/eval/legs.tsv`), so the
  Makefile and the matrix agree through one list.
- **Shards.** About 12 selftest jobs, from 8, within the 20-job cap. The pool per job runs 3 suites on 4 vCPU.

### 2c. Setup cuts

- **A tools cache (T-ci-tools), not a container image.** `ci/tools.lock` pins:
  - PyYAML 6.0.2;
  - the uv-requirements wheels (with hashes);
  - shellcheck, actionlint, and the gitleaks binary built once.

  `scripts/ci-tools.sh` installs them into one dir. Its `actions/cache` key is `sha256(ci/tools.lock)`, so a
  restore takes about 2 s instead of 10–19 s. On a miss it installs from the lock and verifies every sha256.

  The prebuilt pinned image (`ps-ci:26.04` on ghcr, by digest) is the alternative. It is rejected for now: its pull
  cost on hosted runners is unmeasured and is probably 15–30 s for a multi-GB image, which is no better. T-proof-run
  can measure both if the tools cache misses its target.
- **setup-go:** keep the go.mod-pinned toolchain. Its tarball is about 5–8 s and goes into the same tools cache. The
  Go build cache restore stays.
- **fetch-depth.** Full history is required where it carries meaning:
  - `fast`, for gitleaks over history;
  - selftest shards, because the monorepo-assembly fixture tags and the suites that call `git log` / `merge-base`
    need it. Five suites grep for history commands; T-wire-ci confirms which of them read the REAL repo's
    history.

  `attest`, `gates`, `db`, `eval` and `scaffold` go to depth 1. This saves only 1–4 s per job: low value, low risk.
- **attest:** the tools cache brings it from 33 s to about 10 s. `gates` stays, at 3 s; it is the required
  aggregator.
- **The secret scan** keeps scanning FULL history on every run: it is a security gate and is not cached or narrowed.
  It is cheaper only because the binary is no longer compiled each time (about 19 s down to about 3–5 s, ESTIMATE).

### 2d. The weekly or heavy tier

Only one thing moves there: an uncached full run (`GATE_CACHE=off`, every suite, every eval leg) that checks the
cache did not lie, on top of master's verify. No gate leaves the PR path.
- The pinned shellcheck on `benchmarks/eval/selftest.sh` (about 5 GB peak) STAYS on PRs, under the whole-set lint
  key.
- Nothing that protects money or security moves: the secret scan, install-hosts, the db legs and the attest all stay.

### 2e. Is under 60 s reachable? Numbers are ESTIMATES until T-proof-run measures them

**Typical PR (most suites hit), about 45–50 s.** Selftest jobs take about 27 s:
- setup about 10 s;
- gate-cache restore about 2 s;
- hits at about 0.2 s each;
- 1–3 misses at 15 s or less, in the pool.

After that, attest takes about 10 s, gates 3 s, and scheduling gaps about 6 s.

A docs-only PR comes in around 35 s.

**Cold-cache PR, about 65–75 s: NOT reliably under 60 s.** A cold PR is any PR that touches an input every suite
declares (`run-once.sh`, `evidence-record.sh`, `scripts/lib`), or any epoch or tool bump.
- The suites' isolated CPU sum is about 1000 s, ESTIMATED: 1767 s measured under contention, and 108 vs 252 s for
  the one suite measured both ways.
- Spread over about 12 jobs × 3 slots, that is about 28 s of work.
- Add bin-pack slack of about 5 s, setup about 10, attest about 10, gates 3 and gaps about 6.

Getting under 60 s cold needs one of two things: suite CPU under about 700 s (the splits often remove repeated
template copies, which may get there), or more than 20 concurrent jobs. Master pushes run cold in verify mode and are
expected to take about 65–80 s.

## 3. Tasks (DAG)

The write-masks are in `batch-8-ci.json`. Every check runs in `ps-ci:26.04` (2 CPUs) unless it says CI.

| Wave | Task | Check | Mutant that must go RED | Needs a CI run? |
|---|---|---|---|---|
| 1 | **T-budget** | `selftest-budget-selftest.sh`; gate over the weights plus the ledger | a weight row of 16 with no ledger entry; a ledger row whose suite now weighs 15 or less | no |
| 1 | **T-cache-ci-mode** | `gate-run-cached-selftest.sh --mutations` plus the new `evidence-cache-ci-selftest.sh` | a key without the content section (**a cache that never misses**); a hit recorded as `executed`; readonly stores; verify skips the re-run; CI with GATE_CACHE unset serves a hit; a duplicate row in the weights.d files | no |
| 1 | **T-inputs-trace** | `suite-inputs-check.sh` (strace) plus its selftest; every row of `suite-inputs.tsv` passes | drop one traced input from a row; strace missing gives exit 2, not a pass | no |
| 1 | **T-ci-tools** | `ci-tools-selftest.sh`: installs from the lock, verifies sha256s | a tampered hash in the lock is refused; a cache key without the lock hash | **yes** (restore time) |
| 1 | **T-eval-legs** | `selftest.sh <leg>` for every leg in `legs.tsv`; an unknown leg gives exit 2 | **a leg dropped from `legs.tsv`**: the case total across legs is lower and goes RED | yes (leg times) |
| 2 | **T-split-monorepo-root** | every part 15 s or less in ps-ci; the per-family case total equals the pre-split total (350 for `-ci`); `mutation-baseline.sh` in check mode | **a split that drops a suite or a case**: one case deleted from a part, mutation-baseline check RED; one part file deleted, case-conservation RED | no |
| 2 | **T-split-modules** | same as above, for db-observability, ds-gallery and ds-ui | same | no |
| 2 | **T-split-scripts** | same as above, for the listed scripts and probes; whatever is left over goes in the ledger | same | no |
| 3 | **T-wire-ci** | `pr.yaml` and the Makefile wired, as listed after this table | **a skip that hides a red**: a planted failing change inside a cached suite's inputs makes the PR red (a miss runs the real suite); a change to a file a suite reads but does not declare makes master's verify `CACHE LIE` red | **yes** |
| 4 | **T-proof-run** | measured: one cold run (master verify) and one typical PR, per job and per suite, written into `notes/ci-profile-batch-8.md` and `gate-runtime.md`; a draft PR per mutant above, each observed red | none: this task is the evidence | **yes** |

T-wire-ci's wiring:
- readonly on PRs, verify plus save on master;
- the tools cache in every job;
- about 12 shards, with matrix and `EVIDENCE_SHARDS` agreeing;
- eval matrix equals `legs.tsv`;
- the weights re-measured into one file, with the `.d` fragments removed;
- depth 1 where it is safe;
- a weekly uncached job.

## 4. Risks and how each choice is made non-vacuous

1. **A cached green that hides a real failure. This is the main risk.** The cause would be an undeclared input:
   declaring inputs predicts what a suite reads, and the Makefile's lint comment records that such predictions
   failed review four times.

   Countermeasures:
   - The inputs are checked by tracing, not by reading.
   - Master re-runs every hit in verify mode.
   - The weekly run is uncached.
   - A hit is never recorded as executed, so the evidence still says what was not run.

   What stays unproven: inputs from outside the repo (`$HOME`, clock, network). The suites are hermetic by rule.
   Clock-dependent suites take `--volatile-daily`.
2. **Evidence integrity.** The attest might count attested lines as executed, or a CI run might use the cache
   without asking. Each of these is a named mutant in T-cache-ci-mode, and `gates` prints the executed and attested
   counts.
3. **Cache poisoning.** PRs never save, and only master pushes write after a green verify. Entries are content-keyed,
   and the wrapper hash is part of the key. The trust model is the wrapper's own: it does not defend against someone
   with write access to the runner's cache, and GitHub scopes caches per branch.
4. **A split that loses coverage.** The protections are case conservation per family, `mutation-baseline` in check
   mode, the attest denominator and the shard manifests, which already exist.
5. **The cold-path number.** Under 60 s on a cold cache is not promised: section 2e estimates 65–75 s. The 20-job cap
   and contention inflation (2.3x on `monorepo-root-ci`) are the limits.
6. **A flaky timing gate.** The budget is enforced on the deterministic weights. CI duration is only advisory, so
   runner noise never turns a PR red.

## Not validated

- Every number except the 108 s local run and run 47522054357 is an ESTIMATE:
  - the setup time with the tools cache;
  - the per-entry restore cost;
  - the cold CPU sum of 1000 s;
  - the gitleaks scan time without the build.
- Whether `strace` is in `ps-ci:26.04` was not checked.
- Which of the five history-reading suites read the real repo's history was not checked.
- The eval leg internals and the `scaffold` inputs were not read in detail.
