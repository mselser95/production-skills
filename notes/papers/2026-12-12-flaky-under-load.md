# Flaky checks under host load (2026-12-12)

Question: with ~16 agents on a 16-core host (load 140-320) suites hit their alarms and `benchmarks/eval/lint.sh` once reported
"grader exit 1 on the REFERENCE"; 160 contended reruns at lower load never reproduced it; a CI mutant survived only because the
runner launches processes with SIGPIPE ignored. What does the flaky-test literature say, and where in this repo does it bite?

## Sources (all accessed 2026-12-12; DOIs confirmed against Crossref, ACM links answer 403 to curl but the DOI records exist)

1. Luo, Hariri, Eloussi, Marinov, "An empirical analysis of flaky tests", FSE 2014. https://doi.org/10.1145/2635868.2635920.
   Mined fixing commits of 51 projects; async wait (tests that sleep or wait a fixed time for a result), concurrency and test-order
   dependence were the leading root causes; most fixes made the test wait for a condition or add ordering, few "just retried".
2. Parry, Kapfhammer, Hilton, McMinn, "A Survey of Flaky Tests", ACM TOSEM 2021. https://doi.org/10.1145/3476105. Survey of the
   field: causes, cost, detection (rerun, stress, order shuffling) and mitigation; says reruns alone give no bound on the flake rate.
3. Silva, Gruber, Gokhale, Arteca, Turcotte et al., "The Effects of Computational Resources on Flaky Tests"
   (resource-affected flaky tests, RAFT), arXiv 2023. https://arxiv.org/abs/2310.12132. Reruns the suites of many projects under
   different CPU/memory allotments: a large share of flaky tests are resource-affected, they fail more when resources shrink, and
   the failing threshold is test-specific, so one "low-resource" run cannot clear a suite.
4. Lam, Oei, Shi, Marinov, Xie, "iDFlakies: A Framework for Detecting and Partially Classifying Flaky Tests", ICST 2019.
   https://doi.org/10.1109/ICST.2019.00038, and Shi, Lam, Oei, Xie, Marinov, "iFixFlakies", FSE 2019. https://doi.org/10.1145/3338906.3338925.
   Order-dependent tests: shuffle the order and the verdict changes; the fix is state isolation, not retry.
5. Lam, Muslu, Sajnani, Thummalapenta, "A study on the lifecycle of flaky tests", ICSE 2020.
   https://doi.org/10.1145/3377811.3381749. Flakiness is mostly present from a test's first run and persists, so a pass on the
   day a test lands says little. Also Silva, Teixeira, d'Amorim, "Shake It! Detecting Flaky Tests Caused by Concurrency with Shaker", ICSME 2020,
   https://doi.org/10.1109/ICSME46990.2020.00037: injecting CPU stress noise exposes more flaky tests, faster, than plain reruns.

Caveat: the one-line summaries above come from the abstracts and my recollection of the papers; I did not re-read the full texts
(ACM blocks curl), so treat the exact proportions as unchecked and the direction as the claim.

## Findings that apply here (own words)

F1. Fixed time budgets are the classic async-wait flake (1, 3). Our suites use wall-clock alarms as verdicts:
`_shared/probes/bash-portability-selftest.sh:471` (5 s `alarm` around a bash-3.2 fixture; the verdict "finishes" at :482), the
60 s/20 s per-case watchdogs in `scripts/tests/install-hosts-selftest.sh:136-140` and `install-hosts-mutations-selftest.sh:125-129`
(a hit is RC=124, a FAIL), `benchmarks/eval/selftest.sh:61-70` (`SELFTEST_CASE_TIMEOUT` default 120 s). The literature's fix is to
wait on a condition and keep the alarm only as a hang guard far above the real cost; a "must finish in 5 s" assertion is a speed
claim, and speed is what load changes.

F2. Resource-affected failures have a per-test threshold (3), so the check that fails first under contention is the one with the
smallest alarm / unloaded-wall ratio, not "the suites" in general. Measure the ratio per alarm; do not rerun everything.

F3. Reruns at the load you happen to have prove little (2, 3, 5): our 160 contended reruns sampled one load band. Stress injection
(CPU hogs) is the stronger probe (5, Shaker). It is also what a rare "grader exit 1 on the REFERENCE" in
`benchmarks/eval/lint.sh:98,109` needs: the reference run is a fresh process tree per task; a load-timed child there is a suspect
(not proven: the lint failure was not reproduced in this note).

F4. Inherited process state is hidden test input (the order-dependence family, 4, widened to environment). The CI launcher guards
SIGINT only (`scripts/ci-mutation-shard.sh:14,79`); nothing checks the SIGPIPE disposition (`grep -rn SIGPIPE scripts benchmarks`
finds only comments), and a runner that starts steps with SIGPIPE ignored changes how a `cmd | head` writer dies, so a guard under
test can pass when it should be RED. Same shape as the existing SIGINT check, different signal.

## Hypothesis (falsifiable)

H: a wall-clock-alarm check whose alarm is less than ~3x its unloaded wall time changes verdict when 24 CPU hogs are added to the
host, and a check with a larger margin never does. Falsified if, over 5 alarm-bearing suites with 24 hogs, a suite with margin
>= 3x flips, or no check with margin < 3x ever exceeds its alarm in 8 hogged runs.

## Experiment (bounded; `heavy.sh` slots; host ambient load 140-270 throughout)

Hog = `perl -e 'while(1){}'` x 24 per run (`hog.sh`, killed by pid on exit). Baseline = the suite alone at ambient load. 5 suites with
alarms/timeouts, run once each ("hog" = same suite under the 24 hogs):

| suite | baseline | with 24 hogs |
|---|---|---|
| `_shared/probes/bash-portability-selftest.sh` | rc 1, 76 ok 1 FAIL (`run-cut-subst: rc=142`) | rc 0, 77 ok 0 FAIL |
| `scripts/tests/install-hosts-selftest.sh` | rc 0, 52 ok | rc 0, 52 ok |
| `scripts/tests/install-hosts-mutations-selftest.sh` | rc 0, 41 ok | rc 0, 41 ok |
| `scripts/tests/pin-drift-selftest.sh` | rc 0, 32 ok | rc 0, 32 ok |
| `scripts/tests/time-budget-check-selftest.sh` | rc 0 | rc 0 |

(`module-rules-test-selftest.sh` was the 5th candidate; it fails at baseline for a reason that is not load, PyYAML missing for
the host python3, so it was replaced by time-budget-check.) Wall seconds of the install-hosts suite: 901 baseline (includes heavy.sh
slot wait), 431 hogged; of the mutations suite: 165 / 197; not a load signal, the slot queue dominates.

Verdict flipped for 1 of 5 suites, and the wrong way for a monotone story: it FAILED at the lower load and PASSED with hogs. That is
a flake, not a threshold crossing. To see the margin directly, the failing fixture (`cut-subst`, lines 474-482 of the selftest)
was timed 8 times at ambient load 270 and 8 times under 24 hogs, wall seconds against the 5 s alarm:

- ambient: 3.23 3.08 2.67 1.79 2.84 3.48 2.61 1.64  (max 3.48 s, ratio alarm/max 1.4x)
- 24 hogs: 3.31 4.97 4.02 2.46 4.71 6.20 4.87 4.05  (max 6.20 s: one run past the alarm; 4.97 s is 0.03 s from it)

Result: H is supported for the one check with margin < 3x (`bash-portability-selftest.sh:482`, alarm at :471) and not falsified by
the 4 others (their alarms are 20-120 s against sub-second to ~10 s cases; none flipped). Not proven: that the other four never flip
(1 run each), and the `lint.sh` REFERENCE exit-1 was not reproduced (lint.sh was not run).

## Items (not fixed here)

1. `_shared/probes/bash-portability-selftest.sh:471,482` - the GREEN assertion "prefix/suffix cut finishes in 5 s" is load-sensitive
   (measured 1.6-6.2 s). Either measure the slow/fast RATIO of the two fixtures in one process, or raise the alarm to a hang guard
   (>= 30 s) and assert the slow construct exceeds the fast one; the RED side (:489, "must NOT finish in 5 s") has the opposite risk
   (a fast host passes the slow fixture) and needs the same treatment.
2. `scripts/ci-mutation-shard.sh:79` - add a SIGPIPE-disposition entry guard beside the SIGINT one, and a selftest that launches the
   leg with SIGPIPE ignored.
3. `benchmarks/eval/lint.sh:98,109` - when a grader returns an unexpected rc, record the load average and rerun once under a recorded
   label before reporting "on the REFERENCE", so a load-timed child is distinguishable from a broken grader.

## Fixes and measurements (p31)

Setup: 24 `perl -e 'while(1){}'` hogs per run, host ambient load already 150+; the `cut-subst` fixture of
`_shared/probes/bash-portability-selftest.sh` run 10 times per variant (fixture extracted with the selftest's own `runfix`).

- BEFORE (5 s wall `alarm`, the master `runfix`): 7 of 10 runs rc=142 (flip, "still too slow"); a second 10-run sample of the same
  alarm on the bare fixture: 8 of 10 flipped. Flip rate 70-80 % under this load.
- AFTER (`ulimit -t 5` CPU limit, a 120 s wall alarm kept only as a hang guard, SIGXCPU 152 mapped to the old 142): 0 of 10 flipped
  (rc=0 x10); a second sample on the bare fixture 0 of 10. The slow constructs (`run-slow-subst`, `run-slow-cut`) still die of the CPU limit
  in the same hogged runs (rc 152 -> 142), so what the case proves is unchanged: the `${t/"a"/b}` form burns more than 5 CPU s, the cut form does not.
- Mutation of the fix: restoring the tight wall alarm (master's `runfix`) -> the hogged run flips again (7 of 10), so the 0 of 10 is the
  fix's doing, not a quiet host.
- `scripts/ci-mutation-shard.sh`: re-execs itself once through perl with SIGPIPE at the default (a shell cannot un-ignore it, same shape as
  be013620). New case in `scripts/tests/ci-mutation-shard-selftest.sh`: a fake suite that reports its SIGPIPE disposition, launched through
  `rs` (python, which leaves SIGPIPE ignored); mutation (re-exec condition inverted) -> that case RED ("want rc=0, got rc=1"), restored -> 37 ok.
- `benchmarks/eval/lint.sh:98,109`: `t0=$SECONDS` / `$((SECONDS - t0))` only label the kept evidence; no verdict depends on time there, so
  nothing was changed. The one-off "grader exit 1 on the REFERENCE" stays unexplained (not reproduced); not claimed fixed.
- Not proven: other wall alarms listed in F1 (install-hosts 60 s/20 s watchdogs, `SELFTEST_CASE_TIMEOUT`) were left as they are: their
  margins are 10x or more over the idle cost.
- `benchmarks/eval/selftest.d/01-lib-lint.sh` (`7al`, "bad: slow"): the 5 MB keepcell.py inputs were bounded by `limited.py 12` (12 WALL s). Now
  `ulimit -t 12` (12 CPU s) with `limited.py 120` as the hang guard. Same 7 inputs extracted, 24 hogs, 5 runs each: old 4 of 5 runs "slow"
  (slow1 x3, slow2 x1), new 0 of 5. A pegged loop under the new bound still dies (`ulimit -t 2` + a `while 1: pass` child: rc != 0), so a superlinear
  pattern (minutes of CPU) still trips it. Not run: the 03-lib-report-runner `kpmut ... slow` mutants end to end (CI).
