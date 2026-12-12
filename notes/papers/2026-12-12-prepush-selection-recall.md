# Pre-push selection recall: the guard picks checks like a regression-test-selection (RTS) tool, so measure it like one

2026-12-12. Front: SE papers + CI/CD. Trigger: `scripts/prepush-guard.sh` let at least four pushes through that broke master in jobs it
could have run in seconds (a SKILL.md over 500 lines, two new template scripts missing from `VENDORED`, a time-budget table out of step
with re-measured weights). The guard IS a test-selection function: input = the files a push changes, output = the subset of checks to run.
The literature has a vocabulary for exactly this, and one rule: a selector is judged on RECALL (did it select every check that would have
failed) before it is judged on cost.

## What the literature says (own words)

- Rothermel and Harrold, "A safe, efficient regression test selection technique", TOSEM 1997
  (https://dl.acm.org/doi/10.1145/248233.248262). Defines SAFE selection: a technique is safe if it selects every test that could
  reveal a fault the change introduced. Safety needs a dependency model of what each test reads; the cheaper the model, the more tests it
  must select to stay safe. Our `.` rows in `benchmarks/suite-inputs.tsv` are the safe-but-useless end (every change selects the suite, so
  the guard cannot afford to run it); a pathspec row is the precise end, and is only safe when it lists every file the suite reads.
- Gligoric, Eloussi, Marinov, "Practical regression test selection with dynamic file dependencies" (Ekstazi), ISSTA 2015
  (https://dl.acm.org/doi/10.1145/2771783.2771784). File-level granularity, dependencies recorded by running the test once and watching
  which files it opens, selection = any test whose recorded file changed. Cheaper than statement-level and, in their data, as safe in
  practice. Our `scripts/suite-inputs-check.sh` (strace-measured rows) is this design; the 110 suites still marked `.` are the ones
  nobody has traced, and the guard has no dependency data for them.
- Memon et al., "Taming Google-scale continuous testing", ICSE-SEIP 2017
  (https://research.google/pubs/taming-google-scale-continuous-testing/). At a million changes a day Google cannot run every test on every
  change; it selects by the build-graph reverse dependencies of the change and accepts that a few failures surface later (post-submit),
  where a culprit-finder bisects. Two lessons: selection is a pre-submit filter with a post-submit net, and the miss rate is something
  you MEASURE from the post-submit failures, not something you assume.
- Elbaum, Rothermel, Penix, "Techniques for improving regression testing in continuous integration development environments", FSE 2014
  (https://dl.acm.org/doi/10.1145/2635868.2635910). Prioritise or select by recent failure history and by whether a test touches the
  changed code; failure history is cheap and catches the tests that are already known to break.

What we take from them: the guard's selector had no recall measurement, only anecdotes (the four breakages). The cure is the ones above:
a measured dependency table (data, not names in the script), a recall figure computed from post-submit (CI) failures, and the table
extended from each miss.

## Method

- Selection: `prepush-guard.sh --plan --base REV --head REV` (new): runs nothing, prints one `select<TAB>job|suite<TAB>name<TAB>s` line per
  check and `estimate<TAB>s`. It reads git objects and the current mapping tables, so it replays any historical diff against today's data.
- Ground truth: the last 60 first-parent heads of `origin/master`; `gh run list -b master -e push` (one call) found a CI run for 37 of
  them; one `gh run view --json jobs` and one `--log-failed` per failed run (11 runs, 22 calls). 26 of the 60 heads have no decisive run
  (cancelled by the next push), so they neither count as failures nor as passes.
- A failure item is one failing gate (`FAIL <gate> (exit N)`), one failing selftest (`<name>-selftest.sh FAIL` in a shard summary) or one
  failing CI-only job. 29 items in 11 failed runs. An item is SELECTED when the plan of that head's own diff names the check that failed
  (gate: the job that runs the same command; selftest: its path in the plan).
- Recall = selected and failed / failed. Two views: OWN HEAD (the diff of the failing head) and INTERVAL (any head since the last green
  run; an upper bound, because a red run is inherited by every later head until fixed, so the head that shows red is often not the culprit).

## Result (the guard before and after this change; same code, only the data rows differ)

| view | before | after |
|---|---|---|
| per failure item, own head | 7 / 29 = 24% | 12 / 29 = 41% |
| per failure item, interval (upper bound) | 10 / 29 = 34% | 15 / 29 = 52% |

The four named breakages, replayed with `--plan --base C~1 --head C`:

| commit | breakage | check now selected |
|---|---|---|
| 0cbebbd1 | prod-new/SKILL.md 502 lines | `skill-weight` (already, since 6d9c3952) |
| 88bfeea4 | new template script not in VENDORED | `template-vendored-list-selftest`, gate `gates-are-driven-template` |
| 48cba2ca | same, second push | the same two, plus `time-budget` (new selftest row) |
| 794fc59f | weights re-measured, time-budget table not | gate `time-budget` |

Plan cost, over the same 60 heads: estimated seconds median 5 -> 6, p90 42 -> 43 (estimate = suite weight / 4 workers, 5 s floor for the
static jobs; the 120 s weight budget and the heavy refusal are unchanged). A typical push (one SKILL.md or notes file) costs about 5 s.

## What the data still cannot select (residual, honest)

- `mutation-modes` legs (lint-parallel 4/5, twice): a CI-only job running the selftests' mutation modes; the guard runs suites in default
  mode only, and a mutation leg is minutes. CI is the net; no cheap mapping exists.
- Timing-dependent selftests (clickhouse, oracle, sqlserver, integration-train-a failing at c96c48a1): a load failure, not a changed
  input; the flaky-under-load note covers them. Not selectable by file, and not a guard defect.
- assembled-unit-*-selftest, install-hosts-mutations-selftest, sqlserver-selftest after 04535396 / 2ec95a4e: suites still `.` in
  suite-inputs.tsv. Each needs an strace-measured row (`scripts/suite-inputs-check.sh`); the 110 `.` rows are the standing recall debt.
- 26 of 60 heads have no run, so the denominator is the failures seen, not the failures that happened.

## What changed

`benchmarks/prepush-extra-inputs.tsv` gained a gate form, `@gate<TAB>gate id<TAB>pathspec...` (the command comes from
`scripts/evidence-record.sh`, one place; an unknown id refuses the push), and suite rows for `template-vendored-list`,
`evidence-shard`, `skill-weight` and `undefined-helper-check` selftests (the last also pinned to the gate input). Gates: `gates-are-driven-template`, `gates-are-driven-scripts`,
`time-budget`, `undefined-helper`. `scripts/tests/prepush-guard-selftest.sh` pins the mechanism (51 ok) and replays the REAL rows.
Mutation: deleting the time-budget, gates-are-driven-template or template-vendored-list row turns its replay case RED.
