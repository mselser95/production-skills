# Semantic merge conflicts: each push green alone, red combined

Question (2026-12-13): with ~10 agents pushing straight to master, many reds were two changes that are each green
alone and red together (an eval leg added while another change pinned the leg count at 9; a template step changed while
the monorepo parity test pinned its shape; a weights re-measure against a time-budget table). What does the literature
say, how often is it really this repo's failure mode, and what is the cheapest enforceable rule?

Sources are cited from memory and were not re-fetched in this session; a claim I am less sure of is marked (unchecked).

## 1. Literature, in my own words

- **Textual vs higher-order conflicts.** A VCS only sees overlapping edits. Two edits to different lines or files merge
  cleanly and can still break each other: a renamed symbol and a new caller, a count and the thing counted, a table and
  its parser. Studies of merge history (Brun, Holmes, Ernst, Notkin, "Proactive detection of collaboration conflicts",
  ESEC/FSE 2011, the Crystal tool) found that the clean-merge-then-fails-to-build/test case is a real fraction of
  merges, alongside the textual ones. Their remedy is to MERGE speculatively in the background and report the combined
  tree's build and test verdict to the developers BEFORE they push.
- **Awareness instead of detection.** Palantir (Sarma, Redmiles, van der Hoek) and Cassandra (Kasi and Sarma, ICSE 2013)
  attack the same thing earlier: show who is touching what, or schedule tasks so that dependent ones do not run
  concurrently. Cheap, but it needs an ownership model; here the "ownership" is shared registries nobody owns.
- **Keep master green by construction.** Graydon Hoare's "not rocket science rule of software engineering" (2008): the
  repository only ever advances to a state that has been merged with the current tip AND passed the full tests, enforced
  by a robot, not by discipline. Implementations: Bors (Rust), GitHub merge queue, Zuul speculative gating (OpenStack).
  Uber's SubmitQueue (Ananthanarayanan et al., "Keeping master green at scale", EuroSys 2019) shows the cost: a strict
  queue serialises on CI time, so large monorepos build speculative chains (test change N on top of N-1 assuming N-1 passes)
  and use change-conflict prediction to batch the independent ones.
- **Presubmit vs postsubmit.** Google's TAP (Memon et al., "Taming Google-scale continuous testing", ICSE-SEIP 2017)
  runs a cheap, selected presubmit and a broad postsubmit, and accepts that postsubmit finds the combination failures; the
  answer to those is fast culprit finding and rollback, not a bigger presubmit. Selection is the weak spot: a change
  that breaks a test that does not "depend" on its files is exactly what a dependency-selected presubmit misses (see
  `2026-12-12-prepush-selection-recall.md` for this repo's recall numbers).
- **Reading across all of it.** Three levers exist: (a) predict (selection, awareness), (b) serialise (queue, rocket-science
  rule), (c) recover fast (postsubmit plus rollback or fix-forward). A repo pays for (b) in latency; it pays for (c) in
  time spent red.

## 2. Measurement on this repo

Data: every `pr.yaml` push run on master, newest 150 distinct head shas, 2026-12-12 05:55Z to 2026-12-14 02:29Z (GitHub
API, `event=push`, 2 pages; runs of one sha deduped to the newest). Parents from the local first-parent / full parent
graph. CI is only run on master pushes, so a branch-side parent normally has NO run of its own: its state is the nearest
concluded first-parent ancestor (a stated weakness, see Limits).

Window: 150 heads: 61 failure, 49 success, 39 cancelled (a newer push cancels the older run), 1 empty.

### 2.1 Sticky red: what dominates is not the combination, it is pushing onto red

| class of red head | heads | share of 61 |
|---|---|---|
| originating (no red parent in the window) | 12 | 20% |
| inherited (a parent is already red; red persists down the line) | 49 | 80% |

Of the 41 inherited heads whose red parent has its OWN failed run, only 12 (29%) were pushed AFTER that parent's run
had concluded (run `updated_at` earlier than the child's `created_at`); 29 (71%) were pushed inside the parent's CI
window. CI wall time on master: median 514 s, p90 827 s. So the red was not knowable at push time for most of them.

### 2.2 The 12 originating red heads

Class `merge-shaped` = a 2-parent head whose parents (by nearest concluded ancestor) are green. It is an UPPER bound on
"combination": the branch-side parent never had CI, so its red could be the branch alone. `single` = a 1-parent head
over a green parent. Content = what the failing log says (logs older than a few days are gone).

| head | run id | shape | what failed (log) | verdict |
|---|---|---|---|---|
| c9dec0c9 doctor: shellcheck fixes | 49193636291 | single | `attest` aggregate only (needed job not success) | single (cause not isolated) |
| a32834c2 merge into p86/vuln-scan | 49186420823 | merge-shaped | prepush-budget-selftest: `budget 1 ... expected=0 9 actual=0 10` | SEMANTIC (same failure as next row, a continuation) |
| e8ff9e6e merge into p82/eval-rows-leg | 49185633290 | merge-shaped | same: an eval leg added (10) while the budget test pinned 9 | SEMANTIC, confirmed |
| bf3c8b4c merge into p81/pr-yaml-env-exprs | 49184580579 | merge-shaped | `grade_ops-selftest` FAIL 1 (eval extras job) | combination likely, not confirmed |
| 36b2894b merge into p80/baseline-refresh | 49183026682 | merge-shaped | eval-promotion-selftest mutant (same as next row) | continuation of 16db7004 |
| 16db7004 heldout-seen promotion record | 49182445242 | single | eval-promotion-selftest `mutant (accept any legacy)` | single |
| 857e94e1 selftest-weights cassandra 157->60 | 49002888638 | single | `time-budget`: stale exception row (weight 60 is within the default) | single change, selection miss (the table pairing) |
| e766e498 merge into p15/suite-inputs | 48998335988 | merge-shaped | log expired | unverifiable |
| 7f9e5398 merge into p18/fast-db-budget | 48992118566 | merge-shaped | log expired | unverifiable |
| 96ae5a0b merge into p07/nested-run-mutant | 48991413459 | merge-shaped | log expired | unverifiable |
| 4d820007 merge into f59/noslots-todo-literal | 48975814122 | merge-shaped | log expired | unverifiable |
| 5e023a40 select-example selftest | 48946858667 | single | log expired | single |

Collapsing continuations (a32834c2 into e8ff9e6e, 36b2894b into 16db7004) leaves 10 distinct originating events:
**merge-shaped 6 (60%), single 4 (40%)**; log-confirmed combination 1 (e8ff9e6e, the 9-vs-10 leg count, which is the
reported pattern), log-confirmed single 3 (16db7004, 857e94e1, plus c9dec0c9 not isolated); the other 5-6 cannot be
settled from what remains. Honest range for "semantic": **10% confirmed to 60% upper bound**; do not read the 60% as
measured.

### 2.3 What a merge queue would and would not have bought

- It would have removed the combination reds (at most 6 of 10 originating, at least 1) and, by serialising, the 71% of
  inherited reds that were pushed blind inside the parent's CI window: up to 80% of all red heads follow from reds
  born earlier.
- Cost: one lane at median 514 s. Observed arrival 150 heads / 44 h = 3.4 pushes/h, so a single lane is ~49% utilised on
  average and saturates in bursts (10 agents landing within minutes): waits of tens of minutes at the tail. A real queue
  needs a CI workflow (`.github/**`, outside an agent's write mask) and a merge robot, not a local hook.

## 3. Recommendation

1. Do NOT build a full merge queue on this data alone: confirmed combination reds are ~1 of 10 events; the dominant
   cost is sticky red, not the combination. A queue is the right answer only if postsubmit red time stays high after (2);
   decide at the next measurement, through the CI owners (the workflow is theirs).
2. Adopt the cheapest slice of the rule that is enforceable from the pre-push guard: **refuse a push while the newest
   concluded CI run on origin/master is a failure; the fix-forward push says so with `PREPUSH_RED_MASTER=fix`**.
   It stops at most 12 of 61 red heads (the 29% pushed after the red was knowable), about 20%; the rest need the queue.
   It is a bound, not a fix, and it states that.
3. Not done: "refuse a guard plan that ran on a tree older than origin/master by more than N commits". `git push` already
   refuses a non-fast-forward, so a pushed tree always contains the tip at push time; the stale-tree window is closed by
   git. What remains open is the selection side (the merge brings in the other side's files, the guard selects by this
   side's diff): that is the recall work in `2026-12-12-prepush-selection-recall.md`, e.g. a `@gate`/extra-inputs row per
   shared table, which is where 857e94e1 and e8ff9e6e both came from.

## 4. Limits

- Branch-side parents have no CI run: "each parent green" is the nearest concluded ancestor, so merge-shaped is an upper
  bound. A real measure needs CI on branch heads (a workflow change) or replaying each parent locally.
- Logs older than a few days are gone: 5 of 12 rows are unverifiable from content.
- Cancelled runs (39 of 150) hide verdicts; a red under a cancelled head can be counted as originating twice.
- 150 heads, two days, a burst of the same agents: no confidence interval is claimed.

Reproduce: `gh api 'repos/<repo>/actions/runs?event=push&per_page=100&page=N'` (head_sha, conclusion, created_at,
updated_at), `git rev-list --parents origin/master`, classify each failing head by its parents' nearest concluded state.
