# Landing a fan-out: one landing at a time per host

Orchestrators: read this before dispatching more than two agents that push to the same trunk from ONE host.
Tool: `scripts/land-lock.sh <cmd>` ; selftest `scripts/tests/land-lock-selftest.sh` (two mutations must go RED).

## The rules

1. **One landing at a time per host.** The lock is a noclobber-created file holding `<pid> <time> <dir>`. A holder whose pid is dead is
   reclaimed; a LIVE holder is never stolen: after `LAND_LOCK_STALE_MIN` minutes (default 15) a waiter only prints a warning.
   `LAND_LOCK_DIR` (default `$TMPDIR`) must be a path every pusher of the host shares. It is held across fetch, merge, the stale
   suites and the push, so trunk does not move under the holder and fresh suite stamps stay fresh. On exit (also INT/TERM) the lock is
   released and the held time is printed.
2. **Slow work BEFORE the lock.** Tests, lint, your own merges and fixes run outside it. Inside, only the suites the pre-push guard
   lists as stale, run directly (not behind a slot limiter: the holder must not queue behind non-landing work). A merge conflict means
   release, resolve outside, retake. Never hold it while waiting on CI.
3. **A private `SUITE_STAMP_DIR` per agent.** Stamps live in the git common dir, shared by every worktree; one agent's merge or
   re-stamp would stale or overwrite another's.
4. **Measure finished-but-not-landed, not agent count.** Saturation shows as branches that are done and parked, and for how long.
   Ten busy agents is not a symptom; seven finished branches waiting hours is.

## Why (measured, `notes/cycles/2026-12-14-landing-throughput.md`, 48 h on this repo)

181 pushes, master red 20.1% of the window, 135 re-merges of master across 110 branches (up to 8 on one branch). Since stop-the-line
the push rate was 8.0/h against a CI service time of 6.8 min: single-lane utilisation rho = 0.91, an M/M/1 wait of 72 min, and the
busiest hour (9/h) past rho = 1. Landing is a queue near saturation. Every merge invalidated the heavy-suite stamps of every waiting
branch; a re-stamp took about 8 minutes at load 40 and trunk moved faster than that, so branches never converged: a livelock, not a
slowdown. The lock makes it an ordinary queue, because stamps made under it stay valid until the push (the first landing through it
was 8aa2e66b).

## Relation to the literature

Uber's SubmitQueue (`paper:keeping-master-green`, EuroSys 2019) keeps trunk green by testing each change against the changes queued
ahead of it, speculatively and in parallel, and committing in order. This lock is the degenerate single-lane, non-speculative version:
it keeps the serial order and drops the speculation, which is right while landers share one host (a file lock is then a true mutex)
and the held section is seconds. The paper's lesson still applies: with rho near 1 the wait explodes, so the levers are service time
(keep the held section short) and parallel lanes, not more agents. When landers span hosts, or the held section stops being short,
replace the lock with a real merge queue (see `docs/adr/0001-ci-merge-topology.md`).

Refusals before the lock (red master, stale suites, merge conflict, rounds exhausted) write one line to `land-lock-refusals.log` (`LAND_LOCK_REFUSALS_LOG`): `start cause=<red|stale-after-N-rounds|other> rc attempt who`. A non-zero in-lock exit adds `cause=<command-failed|merge-conflict|guard-unreadable|refresh-failed>` to its `land-lock.log` line.
