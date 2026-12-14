# 2026-12-14 landing throughput

Question: how well does the landing system (direct pushes to master behind the pre-push guard, stop-the-line `6c10e54d`, sharded
post-submit CI; ADR 0001) carry ~10 agents, and what would a single merge-queue lane imply at the measured load? Three finished
CI-duration branches could not land today: every `git merge origin/master` staled the heavy-suite stamps and two heavy slots were saturated.

## Method (reproducible)

Script `benchmarks/landing/landing.py` (stdlib), input = two snapshot files, committed under `benchmarks/landing/data/2026-12-14/`:
`git.tsv` (`git log origin/master --since=120h`, 727 commits) and `runs.json` (one `gh run list --branch master --workflow pr.yaml -L 500`
call, 500 runs, 2026-12-07T23:02Z .. 2026-12-14T06:18Z; the API was read once and cached in that file). Reproduce:

```
python3 -I -B benchmarks/landing/landing.py report --dir benchmarks/landing/data/2026-12-14 --now 2026-12-14T06:30:00Z --hours 48
python3 -I -B benchmarks/landing/landing.py collect --out <dir>      # re-snapshot (one gh call)
bash scripts/tests/landing-throughput-selftest.sh                    # 7 cases, incl. 2 mutations that must go RED
```

Definitions (the script docstring is the source):

- **push** = a `pr.yaml` run with `event=push` on master (cancelled runs are pushes too). Rate = pushes / window hours.
- **red** = the newest concluded run (by `updatedAt`) is failure / timed_out / startup_failure. Cancelled and skipped runs are neutral. An
  episode runs from the first red conclusion to the next success conclusion; red share = episode time / window; time-to-green = episode length.
  An episode still open at `now` is counted in the share and left out of time-to-green.
- **branch latency** = per branch name `pNNN/...` taken from `Merge ... into pNNN/...` commits: landing = `createdAt` of the first push run whose
  head contains the branch's newest such merge; first commit = oldest author date among the commits reachable from that merge but not from its
  master parent. Only branches named `pNNN/` count (they exist from 2026-12-12T15:19Z, so all 110 fall in the 48 h window; 0 are cut by the snapshot).
- **re-merge** = a `Merge ... into B` commit beyond the first on one branch: the branch pulled master again before it could land (stale stamps, red
  master, or a moved tip). Failed pushes leave no trace on master except these commits, so they are the observable count of refused/deferred pushes.
- **deferred while red** = branches whose first commit is older than a red episode's start and that landed after its end ("held across"); the stricter
  subset shows a merge attempt dated INSIDE the episode. This is an inference from history, not a guard log: a branch that waited silently and merged
  after the episode is counted only by the first form.
- **queueing** (`prod-architect/references/capacity-math.md` item 9): lambda = pushes/h, S = mean wall (`updatedAt - startedAt`) of runs that reached a
  verdict, `rho = lambda x S`, M/M/1 `Wq = rho/(1-rho) x S`, M/G/1 `Wq x (1 + Cs^2)/2` with the measured Cs^2, M/M/c by Erlang C.

## Results, last 48 h (now = 2026-12-14T06:30Z)

| metric | value |
|---|---|
| window | 2026-12-12T06:30:00Z .. 2026-12-14T06:30:00Z (48 h) |
| pushes (push runs on master) | 181 = 3.77/h mean, 18 in the busiest clock hour |
| run conclusions | cancelled 46, failure 73, success 62 |
| red episodes | 14, red 34659 s (577.6 min) = **20.1%** of the window |
| time-to-green per closed episode | p50 820 s (13.7 min), p90 3866 s (64.4 min) |
| red heads with a red parent push | 44 of 73 |
| branches landed (named pNNN/) | 110 (0 censored by the snapshot start) |
| first commit -> landed, per branch | p50 236 s (3.9 min), p90 1906 s (31.8 min) |
| re-merges of master (merge commits beyond the first, per branch) | 135 (max 8 merges on one branch) |
| deferred while red | 9 branches held across a red episode (first commit before its start, landed after its end; 61 branch-minutes of red waited through); of them 4 branches (4 merge attempts) show a merge attempt INSIDE it; 67 branches landed inside one (fix pushes) |
| CI service time S (runs with a verdict) | mean 497 s (8.3 min), p50 464 s (7.7 min), p90 696 s (11.6 min), Cs^2 0.15 |
| one merge-queue lane at the mean rate | lambda 3.77/h, **rho = 0.52** |
| wait in the queue, one lane | M/M/1 Wq 540 s (9.0 min); M/G/1 (Cs^2 measured) Wq 310 s (5.2 min); P(another arrival in one service) 41% |
| c = 2 lanes | rho 0.26, M/M/c Wq 36 s (0.6 min) |
| c = 3 lanes | rho 0.17, M/M/c Wq 3 s (0.1 min) |
| one lane at the busiest hour (18/h) | rho = 2.49, unbounded (rho >= 1) |

Since stop-the-line landed (`6c10e54d`, 2026-12-14T03:08Z; 3.37 h, a small sample, read as direction only):

| metric | value |
|---|---|
| window | 2026-12-14T03:07:48Z .. 2026-12-14T06:30:00Z (3.37 h) |
| pushes (push runs on master) | 27 = 8.01/h mean, 9 in the busiest clock hour |
| run conclusions | cancelled 5, failure 9, success 13 |
| red episodes | 3, red 4240 s (70.7 min) = **34.9%** of the window |
| time-to-green per closed episode | p50 984 s (16.4 min), p90 1534 s (25.6 min) |
| red heads with a red parent push | 6 of 9 |
| branches landed (named pNNN/) | 21 (0 censored by the snapshot start) |
| first commit -> landed, per branch | p50 137 s (2.3 min), p90 815 s (13.6 min) |
| re-merges of master (merge commits beyond the first, per branch) | 18 (max 5 merges on one branch) |
| deferred while red | 1 branches held across a red episode (first commit before its start, landed after its end; 5 branch-minutes of red waited through); of them 0 branches (0 merge attempts) show a merge attempt INSIDE it; 8 branches landed inside one (fix pushes) |
| CI service time S (runs with a verdict) | mean 410 s (6.8 min), p50 356 s (5.9 min), p90 567 s (9.4 min), Cs^2 0.12 |
| one merge-queue lane at the mean rate | lambda 8.01/h, **rho = 0.91** |
| wait in the queue, one lane | M/M/1 Wq 4315 s (71.9 min); M/G/1 (Cs^2 measured) Wq 2418 s (40.3 min); P(another arrival in one service) 60% |
| c = 2 lanes | rho 0.46, M/M/c Wq 108 s (1.8 min) |
| c = 3 lanes | rho 0.30, M/M/c Wq 14 s (0.2 min) |
| one lane at the busiest hour (9/h) | rho = 1.03, unbounded (rho >= 1) |

Reading:

- Master was red for **20.1%** of the last 48 h (577 min in 14 episodes, one still open); half the red heads (60%, 44 of 73) were pushed on top of an
  already red push, the "red parent" shape trigger 1 names. Failures are 40% of all push runs (73 of 181) and 25% are cancelled.
- Time-to-green per closed episode: p50 14 min, p90 64 min. The long tail is one 4.4 h episode (2026-12-12 17:23Z) before stop-the-line.
- 135 re-merges for 110 landed branches (55% of all `into pNNN/` merge commits are a retry; one branch merged master 8 times). 9 branches were
  held across a red episode, 4 of them with a merge attempt inside it. After stop-the-line the guard lets only fix pushes through: 8 branches landed
  inside a red episode (fixes), 1 was held across one.
- Landing latency measures commit to master (agents commit once, near the end of their work, so this is the landing pipeline, not task time): p50
  4 min, p90 32 min. The p90 is the retry loop above, not CI.
  **Survivor bias:** this figure counts only branches that LANDED. Branches that were finished but sat parked for hours (today p117, p124, p125,
  p127, p139, p141) are absent, so p50/p90 understate the real wait from done to master. The snapshot cannot count them: `git.tsv` is master's
  history, and a branch that has not landed has no commit reachable from master, so its commits and its `into pNNN/` merges never enter it. The
  six names above are from the session log, not from the snapshot; a count needs `git for-each-ref refs/remotes/origin` (or the worktree list)
  captured at snapshot time, which `collect` does not do yet.

## Queueing: what one merge-queue lane implies

- At the 48 h mean (3.77 pushes/h, S = 497 s): **rho = 0.52**, M/M/1 Wq = 9.0 min, M/G/1 (Cs^2 = 0.15) Wq = 5.2 min, so a push spends 13-17 min in the lane
  (Wq + S) against a p50 of 4 min today. P(another push arrives during one service) = 41%: with strict up-to-date merging, 4 in 10 would rebase.
- At the post-stop-the-line rate (8.0/h, S = 410 s): **rho = 0.91**, Wq = 40-72 min. The busiest clock hour (18 pushes) is rho = 2.5 for one lane: the queue grows
  without bound for that hour (a 18-deep burst is 18 x 8 min = 2.4 h behind one lane).
- Two lanes (Erlang C) at the 48 h rate: rho 0.26, Wq = 36 s; at the 8/h rate rho 0.46, Wq = 108 s. Batching (several pushes per run) is the other way out.
- Consequence: one lane is stable on the 48 h average but not on today's rate, and every push pays a full CI service time. It would remove the red share
  (stop-the-line already removes the red-on-red part) but add 13-17 min per landing at the mean. The measurement supports two lanes or batching,
  not one lane; ADR 0001's trigger-5 ceiling (5 pushes/h, rho 0.71) is crossed by the current day, not yet by the 6-day mean (3.19/h).

## ADR 0001 reversal triggers against these numbers

| # | trigger | measured | verdict |
|---|---|---|---|
| 1 | red > 10% of wall-clock over the first full 7 days after stop-the-line AND > 50% of red heads with a red parent | 6 d (mostly before stop-the-line): 12.4%, 56 of 117 (48%); 48 h: 20.1%, 44 of 73 (60%); since stop-the-line (3.4 h): 34.9%, 6 of 9 (67%) | the 7-day window is not complete (re-measure from 2026-12-21); both figures already exceed the thresholds in the 48 h and 3.4 h windows. NOT fired yet, at risk |
| 2 | combination reds > 30% of originating reds | not measurable from run history (needs branch-head CI) | unmeasured |
| 3 | first-seen selection recall < 50% twice | outside this data (`benchmarks/prepush-recall/`) | unmeasured |
| 4 | push latency p90 > 120 s over a week, or critical path p90 > 300 s | critical path p90 268 s over only 3 complete runs (`make ci-durations ARGS='-n 40'`, 2026-12-14; the ADR had 230 s over 20), `suite-inputs` p90 246 s with TREND-UP 130 s -> 227 s; run wall p90 696 s (mean S 497 s, includes runner queueing); push latency not measured (needs the guard log) | NOT fired on the critical path (268 s < 300 s, n = 3, rising); push latency unmeasured |
| 5 | arrivals > 5 pushes/h sustained over 7 days (rho 0.71), or > 20 concurrent agents | 6 d mean 3.19/h; 48 h 3.77/h; since stop-the-line 8.0/h; busiest hour 18/h; concurrent agents not measured | NOT fired (not sustained over 7 d); the last 3.4 h are above it |

## Limits (not proven)

- `git.tsv` has no record of pushes the guard refused before a commit existed; deferrals are inferred from merge commits and red episodes. A
  guard log would give the exact count (ADR 0001 assumption "push latency": still unmeasured).
- Run `createdAt` approximates the push time; a push that did not start a run is invisible. 500 runs is the `gh` limit used and reaches back to 2026-12-07T23:02Z, so the longest
  fully covered window is 6 days (144 h); no 7-day figure is claimed.
- S is the post-submit run wall, which includes runner queueing; a merge lane would run a comparable full verdict, not necessarily the same jobs.
- Poisson arrivals are an assumption: pushes come in bursts (18 in one hour), so the M/M and M/G waits are lower bounds for a bursty source.

## Proof

- `scripts/tests/landing-throughput-selftest.sh`: synthetic history with hand-computed answers (21 checks inside the script), the committed snapshot
  reproduces the committed reports byte for byte, and two mutations go RED: a cancelled run counted as red, a cancelled run counted as service time.
  Registered in `benchmarks/mutation-baseline.md`, `selftest-weights.tsv`, `suite-inputs.tsv`; `counts.py --check` ok.
