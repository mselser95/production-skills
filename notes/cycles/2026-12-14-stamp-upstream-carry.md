# 2026-12-14 stamp upstream carry

Problem: suite stamps (65573f22) are keyed on the suite's input digest and most heavy suites read `.` (the whole tree). With ~10 agents pushing to
master, every `git merge origin/master` changed the tree and staled every stamp. One agent (selftest shard rebalance, p117) merged 4 times in ~70 min,
re-ran ~8 min of heavy suites each round at host load 40-50 and never landed: the guard made heavy-suite changes un-landable under concurrency.

Rule (`scripts/suite-stamp.sh` header, `carry_ok`): a stamp records its commit C (HEAD when taken, only if the suite's inputs were clean against it).
When the digest differs, the stamp stays valid iff (UPSTREAM = origin/master, or `SUITE_STAMP_UPSTREAM`):
1. C is an ancestor of HEAD;
2. every input path that differs between C and the working tree is in `merge-base(C,UPSTREAM)..UPSTREAM` (changed upstream, which master's CI verified;
   a red master refuses pushes anyway);
3. none of those paths is in `merge-base(C,UPSTREAM)..C` (the branch's own changes at stamp time: no overlap);
4. each holds exactly its content at `merge-base(HEAD,UPSTREAM)` (so any branch edit after stamping, committed or not, invalidates the stamp).
A failed stamp (rc != 0) and a stamp without a commit are never carried.

Residual risk: nothing is re-run, so a semantic interaction between disjoint upstream and branch changes (each green alone, red together) is caught by
post-push CI, not by the guard. Measured in `notes/papers/2026-12-13-semantic-merge-conflicts.md`: confirmed combination reds are ~1 of 10 events
(honest range 10% confirmed to 60% upper bound); the paper's own conclusion is not to build a merge queue on that data, and a re-run of ~8 min of
suites per merge is the cost this removes.

Proof: `scripts/tests/suite-stamp-carry-selftest.sh` (13 cases): stamp then upstream-only merge valid; branch edit (committed, uncommitted, untracked)
stale; upstream change on a path the branch also changed stale; stamp on a non-ancestor stale; failed stamp never carried; p117 replay through the
REAL guard (3 later master commits merged, accepted on evidence without re-running; one more branch edit refused). Mutants via `STAMP=<copy>`, RED:
carry anything after the ancestor check (6 cases), drop the overlap check (1), drop the content check (1). Dropping only the "in upstream diff" check or
only the ancestor check stays green: the content check (4) and the overlap/upstream checks cover each other, so those two are defence in depth.

Stamp keying (coordinator finding, same day): stamps sit in `<git common dir>/suite-stamps`, shared by every worktree, and were one file per suite, so
a run of the same suite on another tree overwrote them. Now one file per (suite, digest), 12 newest kept per suite; `check` tries the exact digest,
then every stamp of the suite for the upstream carry. Selftest case: two worktrees stamp one suite on different trees, both stay valid; mutant keeping
only the newest stamp per suite is RED. The carry selftest clears the stamp dir between cases because any stamp of the suite may now carry.
