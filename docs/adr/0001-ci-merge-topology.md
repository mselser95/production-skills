# ADR-0001: Keep direct pushes to master behind a selected pre-push guard, stop-the-line and sharded post-submit CI; no merge queue yet

Status: proposed
Date: 2026-12-14
Deciders: production-skills CI owners (the workflow files are theirs; agents cannot edit `.github/**`)
Reversal level: R2 about 2 person-days to undo (drop the guard hook and stop-the-line check, update the dispatch rules and docs that name them), no data at risk, blast radius every agent that pushes (about 10)

Produced with the `prod-architect` procedure (pipeline intake rows, process cards, decision blocks, reversal triggers), run on this repo on the
modules-empty path of `prod-architect/references/outputs.md`: no `selection.json`, the format is the one `doc-template-check.py adr` enforces.

## Context

About 10 concurrent agents push straight to `master`; CI (`pr.yaml`) runs only on master pushes, so a branch head has no CI of its own.
Three mechanisms sit in front of and behind the push. (1) `scripts/prepush-guard.sh` selects checks from the changed files
(content-scoped), under a per-push wall budget (`PREPUSH_WALL_BUDGET`, default 60 s at the weights' estimate) that defers the rest to CI;
a heavy suite can only be waived with `PREPUSH_HEAVY=ok` plus a passing suite stamp (65573f22). (2) Stop-the-line (6c10e54d): the guard
refuses a push while the newest concluded master run is red; only a fix may set `PREPUSH_RED_MASTER=fix`. (3) CI is sharded
(24 selftest shards, eval legs under 90 s) and measured by `make ci-durations`.

Intake (value | source; `ASSUMED` where not measured):

| Row | Value | Source |
|-----|-------|--------|
| Arrival rate | 150 distinct heads in 44 h = 3.4 pushes/h; bursts of ~10 agents within minutes | `notes/papers/2026-12-13-semantic-merge-conflicts.md` section 2.3 |
| Heads by verdict (window 2026-12-12 05:55Z to 12-14 02:29Z) | 61 failure, 49 success, 39 cancelled by a newer push | same note, section 2 |
| Red heads that sat on a red parent | 49 of 61 = 80%; originating 12 = 20% | same note, section 2.1 |
| Inherited reds pushed inside the parent's CI window | 29 of 41 = 71% (only 12 = 29% pushed after the red was knowable) | same note, section 2.1 |
| Combination ("semantic") share of originating reds | 1 confirmed of 10, upper bound 6 of 10 | same note, section 2.2 |
| Guard selection recall, first-seen failures | 33% (10 of 30) -> 53% (16 of 30) after two data fixes; 73% excluding 8 environment-only items; 20% over all 122 items (standing debt: 110 `.` rows in `suite-inputs.tsv`) | `notes/papers/2026-12-12-prepush-selection-recall.md` |
| Red-hours | 6.2 h red of 33.2 h = 18.8% (75 concluded master runs, 12-12 18:12Z to 12-14 03:21Z; red = newest concluded run failed; cancelled runs skipped). Mostly BEFORE stop-the-line, so it is the baseline | computed from the ci-status run cache with the snippet in `notes/fronts/2026-12-14-prod-architect-ci-topology-dogfood.md` |
| Time-to-green | critical path p50 216 s, p90 230 s, max 249 s over 20 complete runs; slowest job `selftests` p50 172 s / p90 192 s; run wall (start to last update) p50 416 s, p90 607 s; the semantic-conflicts note used a 514 s median lane | `make ci-durations ARGS='-n 40'` (2026-12-14); wall from the same run cache |
| Jobs over the 120 s budget (p90) | selftests 192, suite-inputs 135, db 123 | `make ci-durations` |
| Push latency | `ASSUMED` bounded by the guard's 60 s wall estimate plus the Tier-0 suites that are never deferred; no measured p50/p90 exists | none (gap, see Reversal trigger 4) |
| Team / on-call | ~10 concurrent agents, one human owner for CI config | the dispatch rules |
| Existing state | workflow files outside an agent's write mask; a merge robot does not exist | `AGENTS.md` write mask |

Decision blocks (prod-architect decision loop):

Concern: merge topology (who may advance master, and on what evidence)
Options: A bors-style merge queue | B trunk with post-submit only | C branch per task plus PRs | D direct push behind a selected guard, stop-the-line, post-submit CI (chosen)
Card: `merge-topology-direct-push-queue-or-pr` (moderate, thresholds derived): compute lane utilisation first, keep direct push behind a guard while most red is inherited; `regression-test-selection-recall` (moderate, thresholds derived): judge the selector on first-seen recall; `stop-the-line-and-red-trunk-policy` (moderate, thresholds derived): refuse pushes onto a red head, one fix exemption, red-hours as a scheduled number; `queueing-utilisation-and-littles-law` (strong, thresholds derived) for the lane arithmetic.
Rule applied: the dominant cost is sticky red (80% inherited), a gate that is cheap and enforceable locally attacks it first; a serialising lane is added only when a number forces it.
Numbers: lane utilisation rho = 3.4/h x 514 s / 3600 = 0.49; mean wait at that load by the single-server formula rho/(1-rho) x service = 0.49/0.51 x 514 = ~490 s on top of the 514 s run; a burst of 10 pushes queues the last one ~10 x 514 s = ~86 min; at 5 pushes/h rho = 0.71 and the mean wait passes 20 min.
Decision: D   Reversal cost: R2
Tool: none (process decision, no module applies)

## Options considered

- Merge queue, bors style (A) (reversal R2): rejected because it needs a CI workflow under `.github/**` plus a merge robot (neither exists, both outside an agent's mask), one lane at ~514 s runs at rho 0.49 and puts the tenth push of a burst ~86 min behind, and it would remove only the part of red that the cheaper guard does not: at most 6 of 10 originating reds (1 confirmed) plus the 71% of inherited reds pushed blind inside the parent's window. Kept as the next step, not now.
- Trunk with post-submit only, no guard (B) (reversal R1): rejected because the guard exists for four breakages that a seconds-long local check would have stopped (a SKILL.md over 500 lines, two scripts missing from `VENDORED`, a stale time-budget table), and with 49 of 61 red heads already inheriting red, removing the cheap local refusal raises red-hours above the measured 18.8%; its push latency of ~0 s buys nothing agents are waiting on.
- Branch per task plus PRs (C) (reversal R2): rejected because without a queue it adds a PR round trip (run wall p50 416 s) and still merges onto a moving tip: with strict up-to-date merging, P(another push lands during one 514 s run) = 1 - exp(-3.4 x 514 / 3600) = 38%, so about 4 in 10 PRs rebase and re-run, which is a queue done by hand with the same lane arithmetic and no robot.

## Decision

We will keep direct pushes to `master` by the agents and keep the three mechanisms as one system:

1. The pre-push guard stays content-scoped with the per-push wall budget; deferred work is always printed and always runs in CI.
   Selection recall is a tracked number (first-seen 53%), raised by data rows, never by weakening a check.
2. Stop-the-line stays: a push is refused while the newest concluded master run is red; only the fixing push sets `PREPUSH_RED_MASTER=fix`.
3. `PREPUSH_HEAVY=ok` stays valid only with passing suite stamps.
4. CI stays sharded and post-submit is the full verdict; `make ci-durations` is the time-to-green meter (critical path p50 216 s).
5. A merge queue is NOT built now; the semantic-conflicts note's recommendation 1 stands.

## Consequences

Easier: no new moving part, no wait for a lane, push latency bounded by the guard budget. Harder: master can still go red (originating
reds, 20% of red heads, are untouched by any of this), the guard bound is stated as at most 12 of 61 red heads (about 20%), and recall
is 53% on first-seen failures, so roughly half of the breakage is still found by CI after the push. Accepted knowingly: red-hours of
18.8% as the baseline, and 5 of the 6 `merge-shaped` combination reds possibly still landing. We owe: a red-hours meter that is run on a
schedule (today it is a one-off snippet), a measured push latency, and a CI-branch-head decision before the queue can be judged (the
combination share is an upper bound until branch heads have CI).

Risks (failure mode, detection signal):

| Risk | Failure mode | Detection signal |
|------|--------------|------------------|
| Sticky red persists | agents push onto red inside the parent's CI window (71% of inherited reds) | share of red heads with a red parent above 50% in a 7-day window |
| Recall regresses | a new shared table is not mapped, so a break reaches CI | first-seen recall below 50% in the next two measurements |
| Guard becomes slow | agents set `PREPUSH_HEAVY=ok` or skip to avoid waiting | measured push p90 above 120 s (unmeasured today) |
| Stop-the-line deadlock | red master with no agent assigned to fix, all pushes refused | red run older than 60 min with no fix push |
| Shards drift | selftests p90 192 s and suite-inputs 135 s keep the critical path above 4 min | `make ci-durations` critical path p90 above 300 s |

## Reversal trigger

Reopen this ADR (owner: the CI owners, with the numbers re-measured from the run cache) if any of these holds:

1. Red-hours exceed 10% of wall-clock over the first full 7-day window after stop-the-line (6c10e54d) AND more than 50% of the red heads in that window have a red parent: move to a merge queue with speculative batching (a single lane is only viable below 5 pushes/h, rho 0.71).
2. Combination reds exceed 30% of originating reds once branch heads have CI (today an upper bound of 60%, confirmed 10%): a queue then removes a measured share, not a bound.
3. First-seen selection recall stays below 50% in two consecutive measurements (`benchmarks/prepush-recall/`): the guard is not worth its latency, drop to trunk with post-submit only plus the stop-the-line rule.
4. Measured push latency p90 exceeds 120 s over a week, or the critical path p90 exceeds 300 s: shrink the guard budget or the shards before anything else.
5. Arrivals exceed 5 pushes/h sustained over 7 days (rho above 0.71 for a single lane) or more than 20 concurrent agents: a lane of any kind stops being viable; reconsider per-area ownership instead of one master.

Measured 2026-12-14 (`notes/cycles/2026-12-14-landing-throughput.md`, run cache snapshot `benchmarks/landing/data/2026-12-14/`, `benchmarks/landing/landing.py`): no trigger has FIRED by its own window rule; two are at risk. Trigger 1: red 20.1% of the last 48 h (12.4% over 6 d, 34.9% over the 3.4 h since stop-the-line) and 60% of red heads (44 of 73) on a red push, above both thresholds, but the 7-day window after 6c10e54d ends 2026-12-21: re-measure then. Trigger 5: 3.77 pushes/h over 48 h and 3.19/h over 6 d (below 5/h), but 8.0/h since stop-the-line and 18 in the busiest hour (one lane rho 0.52 at the 48 h mean, 0.91 at the current rate, unbounded in the busy hour). Trigger 4: critical path p90 268 s over 3 complete runs, under 300 s and rising (`suite-inputs` p90 246 s); push latency still unmeasured. Triggers 2 and 3 are not measurable from run history.

## Gaps and open items

- No module applies: CI topology and the pre-push guard are not `prod-new` modules (process ADR path, no `selection.json`).
- Human checkpoint (reversal level R2, below the R3 checkpoint line): not yet answered; status stays `proposed` until the CI owners accept.
- Assumptions to confirm: push latency (owner: CI owners, measure from the guard's own log); red-hours baseline predates stop-the-line.
