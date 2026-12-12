# Mutants and real faults: do the repo's mutants couple to the faults that actually reached master?

2026-12-12. Research (own words) plus an experiment on this repo's own history. No paper text is copied.

## Literature

- Just, Jalali, Inozemtseva, Ernst, Holmes, Fraser, "Are mutants a valid substitute for real faults in software testing?", FSE 2014,
  https://doi.org/10.1145/2635868.2635929. On 357 real faults (Defects4J) the authors asked whether a test suite that kills more mutants also
  detects more real faults. It does, and the link is stronger than for statement or branch coverage once suite size is accounted for.
  About three quarters of the real faults were "coupled": some mutant is detected by every test that detects the fault. The uncoupled rest
  is the useful part: a minority could be coupled by adding or strengthening mutation operators (missing-statement and wrong-call-argument
  faults, for example), and a minority needs no mutation operator at all (a fault whose fix is to add new logic, or a configuration error).
  Read it as "mutants are a good proxy, with a known blind spot of roughly a quarter".
- Papadakis, Shin, Yoo, Bae, "Are mutation scores correlated with real fault detection? A large scale empirical study on the relationship
  between mutants and real faults", ICSE 2018, https://doi.org/10.1145/3180155.3180183. Across many real faults and generated suites the
  correlation between mutation score and fault detection is real but weak to moderate once suite size is controlled, and a high score
  does not guarantee detection. The paper separates suite size from suite quality, and cautions against using the raw score as a target.
- Mutant subsumption and equivalent mutants (Papadakis et al., survey "Mutation testing advances", Advances in Computers 2019;
  Papadakis et al. "Trivial compiler equivalence", ICSE 2015): most mutants are redundant (they are subsumed by a few "dominator" mutants),
  so a count inflates; equivalent mutants (no observable difference) make a score unreachable and cost analysis time.

Consequences for this repo: (1) a case COUNT (benchmarks/mutation-baseline.md, 8941) is a trend, never a coupling claim; (2) the question
that matters is per fault CLASS: does a mutant of that class exist, and is its check on the path the faulty push took; (3) a fault with no
mutant in the catalogue (the "uncoupled quarter") is the work item, and an environment-only fault (runner vs host) is not modelable by a mutant.

## Experiment: the real faults that reached master on 2026-12-12 (each fixed forward)

Catalogues read: the selftests' own mutant batteries (mutation-baseline.md), the `--mutations` modes and `benchmarks/mutation-shards.tsv`
(8 suites). Guard plan read: `scripts/prepush-guard.sh` (registry, portab, lint, hygiene, skill-weight, template, suites). Classes:
(a) mutant exists, its check would have caught it locally, not selected; (b) mutant exists, its check ran only in CI; (c) no mutant of the
class, so a new mutant/check is needed; (d) environment-only, no mutant can model it.

| # | fault (commit that introduced it) | fix | existing mutant / check | class |
|---|---|---|---|---|
| 1 | SKILL.md 502 lines (0cbebbd1) | 58616fe1 | skill-weight-selftest.py:170 "SKILL.md over 500 lines fails"; the guard did not run skill-weight until 6d9c3952 (10:06, after the 09:43 push), so CI only | b |
| 2a | PyYAML 6.0.2 pinned with `--only-binary=:all:`, no wheel for the runner's Python (f2df7fb9) | 981f6bab | none possible: depends on the index and the runner's interpreter | d |
| 2b | db pre-pull loop changed away from the form `db-ci-wired.sh` anchors on (f2df7fb9) | 981f6bab | db-observability-selftest.sh:1789 "pre-pull requirement removed"; gate `db-test-ci-wired` (1 s, evidence-record) is not in the guard and the selftest's suite-inputs row is `.` | a |
| 3 | actions-pinned-fitness (+selftest) not in VENDORED / probe-wiring / digest / golden (40476c9c) | a856c259 | template-vendored-list-selftest (negative fixtures) is RED on the faulty tree (replayed); row `.` in suite-inputs, not in prepush-extra-inputs, so the guard never selects it | a |
| 4 | image-pinned-fitness unguarded empty-array under set -u (fault in the file, fixed by 93e3b051) | 93e3b051 | bash-portability EMPTYARR mutant (selftest.sh:396); guard `portab` runs it for `*.sh` under prod-*/ | a |
| 5 | image-pinned-fitness (+selftest) not in VENDORED again (fab84e08) | 8357377b | same as 3 | a |
| 6 | time-budget.tsv stale after the weights re-measure (c96c48a1) | a956fabd | time-budget-check-selftest.sh "new weight above the default with no exception row FAILS"; gate `time-budget --weights` is static and fast, not in the guard | a |
| 7 | `stat -f %Lp D \|\| stat -c %a D` BSD-first chain; on Linux `stat -f` is the filesystem report and exits 0, so the fallback never ran (ecc9bdb7, benchmarks/eval/selftest.d/01-lib-lint.sh) | f4133c96 | NONE: GNUFLAG flags `stat -c` but exempts any line within 8 lines of a `stat -f` as a "platform branch" (the chain itself is the exemption), and its scan covers only `_shared prod-*`, not `benchmarks/` | c |
| 8 | lint-parallel selftest: the piped-into-head mutant survived on the CI runner, which launches with SIGPIPE ignored (5e2bca00, be013620, 1cd09a32) | same | the mutant existed (nested-run-piped-into-head) and was GREEN on Linux CI only because of the runner's signal disposition | d |
| 9 | strace PTRACE_LISTEN EIO race on the go toolchain (33704536 -> 76d42132) | 76d42132 | none possible: kernel/tracer race | d |

Counts: 9 faults: (a) 5 (rows 2b, 3, 4, 5, 6), (b) 1 (row 1), (c) 1 (row 7), (d) 3 (rows 2a, 8, 9).

- Coupling rate (an existing mutant of the same class): (a)+(b) = 6 of 9 = 67 %; counting only the faults a mutant can model (d excluded): 6 of 7 = 86 %. Row 8 had a mutant of the right class too, but its verdict depended on the runner, so it is counted in (d).
- Where the real loss is: 4 of the 6 coupled faults (rows 2b, 3, 5, 6) were NOT stopped by their mutant's check because the check is not selected by the
  pre-push guard (row 1 because the guard lacked skill-weight then; row 4 was selected by `portab` and so reached master only by a push that skipped the guard): suites whose suite-inputs row is the unmeasured `.` are mapped to a change only when the selftest file itself changes
  (`prepush-guard.sh` "a changed selftest is always a candidate"; `prepush-extra-inputs.tsv` has ONE row). That matches the literature: the
  coupling is not the weak link, test selection is.
- Latent sub-gap found while classifying rows 3/5 (not fixed here, one mutant per task): the vendored-list selftest scans only
  `template/scripts/tests/*.sh`. A TOP-LEVEL script left out of VENDORED with its test listed passes it. Replayed on 40476c9c and fab84e08
  with the tests entry restored: the committed selftest is GREEN (5 cases), a scan of `scripts/*.sh` is RED. Follow-up.

## The new mutant: STATORDER (class c, row 7)

In `_shared/probes/bash-portability-selftest.sh`: rule STATORDER flags a non-comment line in `_shared prod-* scripts benchmarks` where `stat -f`
precedes a `|| stat -c|--format|--printf` fallback, with no platform-branch exemption (the rule exists because that exemption is the hole).
Fixtures: BSD-first RED, BSD-first with `-L` RED, GNU-first clean, uname-branch clean, comment clean, rule-off (the mutation) clean:
6 cases (baseline row 73 -> 91 after merging the concurrent MAKE4 cases; total 8966).

Proof:
- Replayed faulty content (`git show f4133c96^:benchmarks/eval/selftest.d/01-lib-lint.sh` in a scratch root laid out as benchmarks/...):
  committed selftest finds nothing; the new selftest reports `STATORDER benchmarks/eval/selftest.d/01-lib-lint.sh:52`.
- Real tree, new rule on: `bash-portability-selftest: 83 ok, 0 failed` on macOS bash 3.2/5 host. It first flagged a live instance of the same
  fault class, `prod-new/modules/broker-kafka/scripts/kafka-live.sh:29` (BSD-first mode read), swapped to GNU-first in the same change.

Not proven: that no other chain spelling exists (a `stat -f` and its fallback on different lines, or via a function); the rule is line-local.
Not run locally: the full CI shard plan (the weight of this suite, 142 s, is CI's to re-measure).
