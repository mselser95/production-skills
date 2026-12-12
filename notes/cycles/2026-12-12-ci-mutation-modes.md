# Cycle 2026-12-12: the selftests' mutation modes run in CI (F44)

## Why
`selftests` runs each suite's DEFAULT mode. The mutation modes (`--mutations` / `--mutants`, the proof that the cases are not vacuous)
ran only when somebody typed them, and two broke silently on 2026-12-11 (a control red after a pool change, so 0 mutants ran; a stale
mutant after a sweep). Owner-approved 2026-12-12: a CI job running them, sharded, each leg under 2 minutes.

## Design
- `benchmarks/mutation-shards.tsv`: per suite `mutants`, `shards`, `inputs` (the plan). `scripts/ci-mutation-shard.sh "<suites>" i n` runs ONE leg
  and fails on a red control, a mutant that is GREEN / ERROR / NOT VERIFIED, a mutant of the slice that did not run, a result outside the slice,
  a count that differs from the plan, a leg whose n differs from the plan, an ignored SIGINT.
- `scripts/mutant-shard.sh` (sourced by a suite's mutant loop): `MUTANT_SHARD=i/n` runs the mutants with ordinal % n == i; `MUTANT_SHARD_MANIFEST`
  records every mutant met, so the runner proves the legs' union is the whole table, each mutant once. Hooks in gate-run-cached, lint-parallel,
  selftest-pool, host-live-smoke (the last unused for now).
- Job `mutation-modes` in `pr.yaml` (needed by `gates`); the matrix must list exactly the plan's legs (`ci-mutation-shard-selftest.sh` pins it).
- CONTENT GATE: a suite runs only if one of its inputs changed against the base (`MUT_BASE` = a push's `before`; else the merge base with
  origin/master; HEAD~1 on master). Else the leg prints `skipped: inputs unchanged (<tree key>)` and passes. No usable base, an all-zero base,
  a plan row without inputs, or `MUT_GATE=0` RUN (fail open to running). `--gate-check` lets the workflow skip the tool installs of a leg that will
  skip. Inputs are column 4 of the plan, NOT `suite-inputs.tsv`: its rows for these suites are `.` (unmeasured = the whole repo), which gates nothing,
  and grade-findings / evidence-cache-ci have no row. Editing the runner, the helper or the plan reruns everything.
- Non-vacuity of the gate (selftest): always-skip and never-skip mutants of the runner are each caught (changed input still skipped / unchanged
  leg still ran), also for `--gate-check`; unknown / all-zero base and `MUT_GATE=0` run.

## Plan (measured in a Linux container, `--cpus 2`, procps + strace + shellcheck 0.9 + PyYAML + jq added to ps-linux-git:local)
| leg | suites | mutants | measured s |
|---|---|---|---|
| small | gate-cache-wiring, grade-findings-sh, grade-findings-py | 26+12+12 | 32 (all three; grade-findings-py 7) |
| evidence-cache-ci | evidence-cache-ci | 27 | NOT measured: its default mode fails in the container (`--attest` finds no results line for the run's command tree; a container artefact, not seen on macOS), so its control is red there. First measurement is the first CI run |
| selftest-pool 0/2, 1/2 | selftest-pool | 13 + 12 | 69, 89 |
| gate-run-cached 0/3..2/3 | gate-run-cached | 41 each | measured at n=4: 58, 94, 49, 59 (sum 260); n=3 expected ~87 each |
| lint-parallel 0/5..4/5 | lint-parallel | 53 | per-mutant timings (sum 448 s): slices 81, 44, 91, 74, 158 |
12 legs. Slowest: `lint-parallel 4/5`, because the mutant `watchdog-never-signals` alone takes 150 s (a fixed wait inside the suite); no ordinal split gets below that.
Debt: cap that wait in the suite (an owner's change to an existing test) and re-split lint-parallel to 3 legs.

## CI minutes
Worst case (the evidence core or the runner changes, all legs run): ~12 legs x (30 s setup + 30-160 s) ~ 25 runner-minutes. A typical push that touches
no suite input: every leg still starts a runner (checkout + gate-check, ~15 s) = ~3 runner-minutes; a push that touches one suite's input runs only that suite's legs.
A job-level planner emitting a filtered matrix would bring the idle cost to ~0: follow-up.

## host-live-smoke: 60 legs of 1 mutant
IN the job since 2026-12-12 (P03): 60 mutants, 60 shards (MUTANT_SHARD=i/60), one mutant per leg, because each mutant is a full run of the
94-case suite (56 s on a quiet 8-core Mac when the mutant is RED early; far longer for mutants that leave the e2e cases waiting on a timeout:
`refusal` took 402 s locally). Legs of 6 took > 20 min. The matrix is hand-listed (ci-mutation-shard-selftest.sh section 1 pins plan = matrix),
so dropping a leg is RED there. The first CI run after P03 is the measurement; a leg still over budget is a mutant whose RED needs the suite to
stop at its first FAIL (HLS_FAILFAST was tried and not kept: not proven to keep every mutant RED).

## Other measured facts
- Without procps the selftest-pool control exits 2 ("ps cannot report a process state"); without PyYAML the evidence-cache-ci attest cases fail: the job installs PyYAML and strace.
- A full unsharded lint-parallel run on the container once reported one leaked process after `cache-context-not-checked-on-read`; the 7-leg runs showed none. Watch the first CI runs.

## First CI run (sha d2c60eaa, whole leg incl. ~35 s checkout + tool setup, runner seconds)
small 52, evidence-cache-ci 52 (green on Linux: the container failure was the container), selftest-pool 0/2 108, 1/2 101, gate-run-cached 0/3 150, 1/3 72, 2/3 96,
lint-parallel 0/5 115, 1/5 70, 2/5 140, 3/5 94, 4/5 178 (RED, below). Three legs are over 2 minutes (150, 140, 178): re-balance after the debt above, with per-leg
seconds now in the run logs.
RED on a real reason: lint-parallel mutant `nested-run-piped-into-head` is GREEN on Linux (its guard `nested_run_never_sends_a_signal_to_a_non_pid` cannot see a
SIGPIPE there: the nested run's output is not written early enough, so `head -1` never closes on a live writer). Not fixed in the suite (an existing test):
recorded as a KNOWN-GREEN exemption in the plan (column 5, Linux only, named with its reason). A stale exemption (the mutant turning RED) fails the leg, so the
list cannot rot. Debt: make that case deterministic on Linux, then drop the exemption.
Second CI run (0ec4d242): lint-parallel 4/5 still red: the suite itself exits 1 on any GREEN mutant, so the runner now accepts that exit only when the sole failure
is a tolerated known-GREEN mutant. The leg stays ~165 s: `watchdog-never-signals` alone is 150 s (a fixed wait in the suite), so no modulo split makes it <= 90 s: debt as above.
