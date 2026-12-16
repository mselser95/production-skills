# Which master commits have their own CI verdict (p308, 2026-12-16)

Measured with `python3 -I scripts/ci-verified-by.py measure --days 7` (window 2026-12-09 22:30Z .. 2026-12-16 22:30Z; 574 pr.yaml push runs of
master read through `gh api`). Facts first; the policy evaluation is at the end. Proof of the tool: `scripts/tests/ci-verified-by-selftest.sh`
(24 cases on a recorded run list + 6 mutants, all RED).

## What the verdicts are

`ci-verified-by.py verdict <sha>`: OWN-GREEN / OWN-RED (the newest concluded run whose head IS the sha), PENDING (its own run is live),
VERIFIED-BY <d> (no own verdict; the oldest green run whose head contains the sha: it proves the combined tree <d>, not the sha alone),
UNVERIFIED (nothing green contains it yet). Exit 0 / 1 / 2 / 10 / 3. The four shas named in the dispatch: all VERIFIED-BY a descendant
(`bc611930` by `6f20ee91`, `c9dc4882` by `7cd1a5a7`, `d67b2f80` by `c03208c9`, `5064af84` by `8a41e769`).

## 1. The measurement (7 days)

The unit matters. A lander merges master into its branch and pushes, so a landing's FIRST parent is its own side and the previous master tip is the
SECOND parent: `git log --first-parent` skips most pushed tips (304 first-parent commits against 514 distinct pushed heads in the same week) and 184 of
those 304 have no run at all, simply because they were never a push head. Both views are reported; the one that answers "did this push get a verdict"
is the pushed tip (one per distinct run head).

| | pushed tips (514) | first-parent commits (304) |
|---|---|---|
| own concluded run (success or failure) | 400 = **77.8 %** (230 green, 170 red) | 112 = 36.8 % (70 green, 42 red) |
| no own verdict | 114 = 22.2 % (113 cancelled, 0 without a run, 1 not yet verified) | 192 = 63.2 % (7 cancelled, 184 never a push head) |
| gap to the next green descendant, commits | median 3, p90 12, max 32 | median 4, p90 14, max 29 |
| gap, minutes (own run creation, else commit time, to the descendant run's completion) | median 25.9, p90 55.4, max 259.9 | median 64.5, p90 1484.5, max 1913.2 (a long red stretch, commits without a run) |
| red onsets (an own-red whose nearest older own verdict is green) | 54; 9 with k>1 suspects, max k 3 | 20; 15 with k>1, max k 11 |
| extra bisect runs, sum of ceil(log2 k) over onsets with k>1 | 14 | 38 |

Reading: 22 % of the pushes the lander sees never get their own verdict, the typical wait for a green descendant is 3 pushes / 26 min, and 9 of 54
red onsets (17 %) had a culprit among 2-3 candidates only one of which has a verdict: the bisect costs 14 extra runs in the week, at most 2 per onset.
The first-parent column is what a `git bisect --first-parent` would face: it is worse (k up to 11) because most of its commits never ran alone.
The 42 % red share among concluded tips (170 of 400) is the same population the ci-wall-trend note counts; the verdict script adds no cause.

## 2. Why they were cancelled (a finding that changes the question)

`pr.yaml` already has `cancel-in-progress: ${{ github.event_name == 'pull_request' }}`: it is FALSE for push, so a running master run is NOT cancelled
by a newer head. The cancellations come from the group itself (`group: workflow-ref`, one group for all of master): GitHub keeps one running and one
PENDING run per group and a newer arrival cancels the older PENDING one. Check: of the 126 cancelled master runs in the window, `jobs?filter=latest`
reports 0 jobs for 124 (they never started: superseded while pending) and jobs for 2. So they cost no runner minutes, and `cancel-in-progress: false`
for master (the dispatch's example) changes nothing: it already is. The only lever is the group key.

## 3. Policy evaluation (nothing changed in pr.yaml here)

Option A, give every push its own group: `group: ${{ github.workflow }}-${{ github.event_name == 'push' && github.sha || github.ref }}` (PR behaviour
unchanged). Every pushed tip runs to its own verdict and master runs stop serializing.

Cost, measured: a completed run uses 4423-6399 slot-seconds (12 sampled success/failure runs, jobs API started to completed, median ~5300 s, 51-110
jobs). The 113 runs now cancelled would add 113 x 5300 = 599k slot-s = **166 runner-hours per week (+28 % master runs: 400 -> 513)**, about 24 h/day.
Capacity is the 20 slots (ci-wall-trend note): 72000 slot-s per hour, i.e. 13.6 full runs per hour at 100 %. Pushes peak at 19 per hour (median 5, p90 13),
so the peak hours exceed capacity as soon as the cancelled ones run. A 10-minute fluid-queue model of the week (arrivals priced 5300 slot-s, 20 slots, the
real push times; the 109 PR runs priced as a full run each, an upper bound since cancelled PR runs cost almost nothing):

| scenario | mean utilization | max backlog | worst extra wait | time with a backlog |
|---|---|---|---|---|
| now, master only | 17 % | 65 slot-min | 3 min | 1 % |
| option A, master only | 22 % | 632 slot-min | **32 min** | 10 % |
| now, master + PR runs | 21 % | 663 slot-min | 33 min | 6 % |
| option A, master + PR runs | 26 % | 1522 slot-min | **76 min** | 15 % |

The extra wait lands in the busiest hours, on the same 20 slots the landers' own pre-landing CI and every PR use, and a lander waits on the master
verdict (stop-the-line) in exactly those hours. Mean cost is small (+5 points of utilization), the peak cost is what hurts (worst wait x10 for master
alone). The model ignores the shard-plan changes and treats the cost as constant.

Option B, keep the policy and make the gap cheap to close: (1) landers and reviewers report the verdict by `ci-verified-by.py` (this task), so "green"
is never claimed for a commit that only has a green descendant; (2) when a red onset has k>1 suspects, run the ONE missing verdicts on demand (the
bisect over the k-1 commits without a verdict, <= 2 runs per onset, 14 runs in the week against 113). That needs a `workflow_dispatch` (or a PR) trigger
on the suspect sha; pr.yaml has none today and is not changed here.

Recommendation: **keep the concurrency group as it is (B), do not move to per-sha groups now.** Option A buys a verdict for 113 pushes a week that are
bisect-relevant in 9 red onsets, for +166 runner-hours and a x10 worse peak wait (3 -> 32 min master only, up to 76 min with PR runs); B resolves those 9
onsets for about 14 runs. Revisit A when the 20-slot cap is lifted or a master run costs far fewer slot-seconds (re-run the fluid model with the new cost), or if red
onsets with k>1 exceed ~25 % of onsets (9 of 54 = 17 % now).

## LAND.md text proposal (not applied; LAND.md is not edited by this task)

Replace the line in "Watch CI on the head containing your commit ..." (`cancelled ≠ green: follow the newer head`) with:

> Watch CI to a REAL conclusion. `cancelled` is not a verdict: master's one-running-one-pending group cancels a pending run when a newer head
> arrives (124 of 126 cancelled runs in a week never started a job). Report the verdict of your sha with
> `python3 -I scripts/ci-verified-by.py verdict <sha>`, one call per landed sha, never in a poll loop (use `scripts/ci-status.sh wait` to wait):
> `OWN-GREEN` is "CI green"; `VERIFIED-BY <descendant>` is "carried by a green descendant (combined tree), not green alone" and must be said as such;
> `OWN-RED` means fix forward now; `UNVERIFIED` / `PENDING` mean keep following the newer heads. Never write "CI green" for a sha whose verdict is
> VERIFIED-BY. When a later red appears and your sha was VERIFIED-BY, a bisect must run it by itself.

Add to the BEFORE-claiming-landed line: `... && python3 -I scripts/ci-verified-by.py verdict <sha>` and quote its one-line output in the hand-back.
