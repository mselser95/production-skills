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

## Re-measure 2026-12-13 (second section; the numbers above stay as measured)

Since the first measure the guard gained 31 read-derived rows (baf73207), `@eval` leg selection (69bce5f4), a per-push wall budget with
deferral (7181730e, cbc1ebc7) and `@catcher` rows. Same method, same ground truth (CI failures per head), with the three changes below.

### Method, and how it differs from the first section (honest)

- Heads: the newest 100 master pushes that have a `pr.yaml` run, 2026-12-12 15:54Z to 12-14 01:21Z (the shared `scripts/ci-status.sh` cache holds
  exactly the newest 100 runs; the task asked for ~120, paging for more was outside "cached API use only"). A head is a PUSH TIP, not a
  first-parent commit: most pushes are merges of `origin/master` into a branch, so the first-parent walk of the first section follows the branch
  side and misses most pushes (12 of 120 first-parent commits had a run, 100 of 100 tips do).
- Diff of a head: `merge-base(head, previous push tip)..head`, i.e. what the guard computes at push time over the master tip. Plan:
  `prepush-guard.sh --plan` against TODAY's mapping tables (so the heads are judged by the current rows).
- Ground truth: 27 success, 44 failure, 29 cancelled (no verdict). Failures from `scripts/ci-status.sh failures <sha>` (cached per run id).
  Items: 122 failing items over the 44 failed runs. A red master is inherited by every later head until fixed, so the new `first-seen` view
  counts an item only at the first failing run it appears in (30 items): that is the head that most likely introduced it, and it is the
  recall that answers "would the guard have stopped the push that broke master". The first section's `own head` view is the all-items row
  (it was 29 items in 11 runs then; 122 in 44 now, mostly inherited, so the two all-items figures are NOT like for like).
- Verdicts: `selected` = the head's own plan has a `select` line for the failing suite / gate job / eval leg; `deferred` = a `defer` line
  (the guard names it, CI runs it); `missed` = neither.
- Reproduce (everything under `benchmarks/prepush-recall/`; needs the ci-status cache of 100 runs, no network beyond it):
  `bash scripts/ci-status.sh failures <sha>` for each failed sha in `jq -r '.workflow_runs[]|select(.conclusion=="failure")|.head_sha' ~/.cache/ci-status/runs.json`
  (fills `failures-<run id>.txt`), then `bash benchmarks/prepush-recall/plans.sh ~/.cache/ci-status/runs.json <outdir>` and
  `python3 -I benchmarks/prepush-recall/classify.py <outdir> ~/.cache/ci-status`. A later run sees later heads: the window slides.

### Result

| view | items | selected | deferred | missed | recall (selected) | recall (selected+deferred) |
|---|---|---|---|---|---|---|
| all items, own head, mapping as of this measure | 122 | 24 | 2 | 96 | 20% | 21% |
| first-seen items (the introducing head), same mapping | 30 | 10 | 1 | 19 | 33% | 37% |
| first-seen, with the two data fixes below | 30 | 16 | 1 | 13 | 53% | 57% |
| first-seen, excluding the 8 environment-only items | 22 | 16 | 1 | 5 | 73% | 77% |

Then -> now, on the first section's own-head view: 24% -> 41% -> 20% (all items) is a change of population, not of guard (see method); on the
introducing-head view the first section had no such cut. Plan cost (estimate = suite weight / 4 workers, the 120 s weight budget and the 60 s
wall budget unchanged): median 17 s, p90 45 s, max 67 s over the 100 heads (first section: 6 s / 43 s over a different head population; these
heads carry more selftest and pr.yaml changes). Wall time of `--plan` itself: median 2 s, p90 3 s. 39 of 100 plans print at least one `defer`.

### Every remaining miss (first-seen items, after the fixes)

| head | failing check | why the guard cannot select it |
|---|---|---|
| e766e498, c24e2d95, 2a6caee0, cbbfba6f | CI job `suite inputs (trace the cached rows, shard 2 of 4)`: `select-example-selftest.sh` exited 1 under strace | ENVIRONMENT-ONLY and CI-only: `strace: ptrace(PTRACE_LISTEN): Input/output error` on the runner; the guard runs no strace leg. Four heads, one cause: a flake finding for `scripts/suite-inputs-ci.sh`, not a mapping gap |
| 65691850 (kp1, kp2, kp3) | eval harness legs kp1/kp2/kp3: `7ax/7ay mutant RED on 'slow' -- timed out` | ENVIRONMENT-ONLY: a timeout under runner load; the head changed no eval input (the same case failed in `core` at ba40e970 and kp1 at 04535396) |
| 16db7004 | `eval-promotion-selftest.sh`: `pending-probe allowance expired (2026-12-14)` | ENVIRONMENT-ONLY: the clock; no push changed anything, CI crossed the date at 00:05Z |
| 672adb83 | `mutation-modes (lint-parallel 0..12/13)` | CI-ONLY leg: mutation modes cost minutes; the guard runs default modes (unchanged from the first section) |
| a3099d4c | `monorepo-root-ci-selftest.sh` (parity: the go root leg lacks the unit's `go build -trimpath` step) | no mapping can help: the head's own diff is `benchmarks/eval/selftest.sh`; the break came with the master side of the merge (semantic merge conflict). `monorepo-root-ci` IS a `@catcher` and was selected at 40476c9c, where it was the head's own change |
| e766e498 | eval leg `core`, case `7ev1 failed grader check keeps g.out + meta` | unclassified: no `benchmarks/eval` input in the diff (suite-inputs-ci.sh, weights, baseline); repeats at c96c48a1; most likely load or `/tmp` |
| 6e0357f4 | CI job `fast gates` | unclassified: the cached log slice holds no FAIL line (diff is pr.yaml + a note); would need the raw job log |
| bf3c8b4c | eval leg `extras`: `grade_ops-selftest: FAIL 1` | unclassified: the diff touches no prod-ops input; no detail in the cached slice |
| fab84e08 (DEFERRED, counted apart) | `evidence-shard-selftest.sh` | the guard named it and left it to CI under the wall budget; it is the only deferred item |

Three of the 13 misses are unclassified because the cached failure slice keeps only `FAIL` lines. 8 are environment-only, 1 CI-only, 1 a merge interaction.

### What the re-measure fixed (data rows + replay cases)

Two misses had a data cause and 6 items between them (`benchmarks/prepush-extra-inputs.tsv`, bottom, with the evidence in a comment):
- 04535396: five `assembled-unit-<db>-selftest.sh` (cassandra, clickhouse, dynamodb, oracle, sqlserver) failed at once. Each runs the lib's recogniser
  over the REAL clickhouse and sqlserver module selftests and assembles its own module; the push changed the sqlserver selftest and check script.
  All five were `.` rows with no extras row: five rows now name the lib, `scripts/assemble.py`, the two module selftests and their module dir.
- e8ff9e6e (and its inherited a32834c2): `prepush-budget-selftest.sh` counted 10 eval parts where it expected 9; it reads the part list
  (`benchmarks/eval/selftest.sh`) and weights (`benchmarks/prepush-eval-weights.tsv`), neither among its inputs. Both appended to its row.

`scripts/tests/prepush-guard-selftest.sh` gained two replay cases (04535396 selects the five suites; the eval-weights change selects the budget
selftest), 53 ok. Mutation: restoring the old table turns exactly those two cases RED (51 ok, 2 failed); revert GREEN.

### Not proven

- Recall is over failures CI saw: 29 of 100 heads were cancelled by a newer push and carry no verdict, so a failure on them is invisible.
- The three unclassified misses may be selectable; the cached failure slice cannot say.
- The window is 100 tips, 44 failed runs, about 1.5 days of master during a very busy run of pushes; the percentages move by several points per item.
- Heads are judged against today's tables: a miss that an older table also had counts the same; a row added since counts as a catch the guard did not make at the time.
