# Materialized view as a cache

A derived table that is kept by refresh, not filled on a miss: a query result (a summary, a join, a ranking) is computed ahead of time and read as a plain table. The cache never decides what to load; a refresher decides when to bring it up to date, and a reader gets whatever the last completed refresh left.

Reference subject: `materialized_view`. Vectors: `patterns/vectors/materialized_view.json`. Reading the vectors: `patterns/vectors/SCHEMA.md` ("The materialized_view and in_process patterns"). The reference is `patterns/ref/matview.py`: a source table with a change log, a view, refreshers; no database, no threads.

Words used. A POSITION is a number in the change log; a transaction takes its position when it begins and its entry becomes visible when it commits, so positions become visible out of order. The WATERMARK of a view is the position at or below which every change is applied (a refresh applies the changes from just above the watermark up to and including its horizon, then the horizon is the new watermark). A refresh has two steps: START (take the snapshot and the work) and FINISH (swap). AS-OF is the source time such that every change committed before it is in the view.

## Contract

1. [mv.a] Staleness is measured from the SOURCE commit time. A refresher that starts every `period_ms` and takes `duration_ms` to finish makes a change visible at most `period_ms + duration_ms` after it committed (the worst case is a commit just after a snapshot). Every read reports the view's watermark, its as-of time and its age (now minus as-of), so a caller can see how stale it is. A view that was never built answers `not-built`, not an empty result. As-of is the start time of the refresh, or the commit time of the oldest change not yet applied when that is earlier, so an open transaction shows up as age, never as a false claim of freshness; the bound above then grows by the longest transaction.
2. [mv.b] A refresh is atomic to readers: it builds the new contents on the side (a full rebuild from nothing, an incremental batch on a copy) and publishes data and watermark together in one swap. A reader between start and finish sees the previous view in full; no reader sees half a rebuild or half a batch.
3. [mv.c] An incremental refresh reads the log from the view's watermark up to a HORIZON: just below the oldest open transaction (or the highest position handed out when none is open). Anything above the horizon waits for the next refresh. A cursor that resumes after the highest position seen loses a transaction that took an earlier position and committed later. A rolled-back transaction frees the horizon. The first build, and any repair, is a full rebuild; a periodic full rebuild is the safety net for drift the incremental path cannot see.
4. [mv.d] Apply is idempotent and handles deletes. A change is an upsert under a version fence: an entry whose position is not newer than the row's last applied position is ignored, so a replay or an out-of-order duplicate changes nothing and counts no changed row. A delete is its own log entry and leaves a tombstone with its position, so a replayed older insert cannot bring the row back. For an aggregate the fence is the view's watermark, swapped together with the value.
5. [mv.e] Two refreshers never corrupt the view. Either a refresh lock makes the second one skip, or the swap is monotonic: a refresh that finishes with a horizon below the view's watermark is discarded. With neither, the older refresher finishes last and takes the view backwards (watermark and rows).
6. [mv.f] Read-your-writes is NOT provided. A write returns its log position; a reader that needs its own write waits until the view's watermark is at least that position (equal is enough), for at most a timeout, and then falls back to the source, or fails with an error when the contract of the caller forbids a source read. It never serves the stale view after the timeout.
7. [mv.g] A failed refresh changes nothing readers see: the previous view keeps serving and its age keeps growing. The metrics are the as-of age, the last success time, the rows the last refresh changed, its duration, the consecutive failures and the failure, skip and discard counts. The alert threshold follows the bound: a healthy view is never older than `period_ms + duration_ms`, so an as-of age above that means a refresh was missed; each further missed period adds `period_ms`, which gives the page threshold for the number of failures you tolerate.
8. [mv.h] An aggregate view is maintained from deltas only where the aggregate can be inverted. A sum and a count are adjusted by new minus old (the log carries the before image) and need no scan. A minimum or maximum is adjusted when a row improves it, but must be recomputed from the source at the refresh's snapshot position when the row that holds it is deleted or moves the wrong way. A distinct count cannot be adjusted by a delta at all, since the delta does not say whether another row holds the same value: any change to the value set recomputes it, unless the view keeps per-value counts of its own.

## Store requirements

No cache-redis function applies: the store is Postgres (or any database with transactions), and the staleness bound is the refresh period plus duration, not a TTL. What the database provides and what a hand-kept summary table must add:

- `CREATE MATERIALIZED VIEW` stores a query result that is NOT updated by writes to its source tables; `REFRESH MATERIALIZED VIEW` re-runs the whole query and replaces the contents. There is no built-in incremental refresh: a refresh is a FULL recompute, so its duration grows with the size of the source, not with the size of the change (from documentation knowledge, not run here).
- Plain `REFRESH MATERIALIZED VIEW` takes a lock that blocks readers of the view while it runs; the contents are replaced as one transaction, and a failed refresh leaves the old contents (from documentation knowledge, not run here).
- `REFRESH MATERIALIZED VIEW CONCURRENTLY` keeps the old contents readable while the new result is computed and then applies the difference. It needs a unique index on the view that covers plain columns and all rows, and the view must already be populated; it takes a lock under which reads continue and a second refresh of the same view waits for it, and it is usually slower than the plain form (from documentation knowledge, not run here).
- Nothing schedules a refresh: a job, a cron-style extension if installed, or the application must call it, and the last-refresh time is not recorded by the database unless you record it (from documentation knowledge, not run here).
- A hand-kept summary table gets the swap from MVCC: update the rows and the watermark row in ONE transaction, and readers see all of it or none of it; a rebuilt table can be swapped by renaming inside a transaction, which takes a brief exclusive lock (from documentation knowledge, not run here).
- Idempotent apply is an upsert with a version guard: `INSERT ... ON CONFLICT (key) DO UPDATE ... WHERE` the incoming position is greater than the stored one, and a delete is a row with a deleted flag, or a tombstone table (from documentation knowledge, not run here).
- Sequence values are handed out when a value is requested and are not returned on rollback, so a sequence-ordered cursor is subject to the late-commit loss above. A safe horizon needs the oldest in-progress transaction: the lowest in-progress transaction id of a snapshot can be read from SQL, but that bounds the positions ONLY when the log positions ARE transaction ids (a sequence value has no such relation to a transaction id); otherwise use a change feed in commit order such as logical decoding, which keeps WAL on the primary for an unconsumed slot (from documentation knowledge, not run here).
- One refresher at a time can be enforced with an advisory lock held for the refresh; a session-level lock is released if the session dies, a transaction-level one at commit or rollback (from documentation knowledge, not run here).
- A monotonic swap, for refreshers that are not excluded, is a conditional update inside the swap transaction: `UPDATE refresh_ledger SET watermark = :horizon ... WHERE watermark <= :horizon`, and the transaction commits the rows only if that update changed a row (zero rows: roll back, the refresh is discarded) (from documentation knowledge, not run here).
- The watermark, the last success time and the row count belong in a small refresh ledger table written in the same transaction as the apply, so the as-of age is a query, not a guess (from documentation knowledge, not run here).

## Failure modes

- A cursor on `id > last_seen`: a transaction that took a lower id and commits later is skipped for good, with no error, until a full rebuild.
- Refresh in place (delete then refill): readers see an empty or half-filled view for the duration of the refresh.
- No exclusion between refreshers: a slow refresher swaps in an older snapshot over a newer one.
- A delta applied twice (a replay after a crash that lost the watermark): a sum drifts by the replayed amount, silently.
- A minimum, maximum or distinct count adjusted from deltas: right until the first delete of the row that holds it, wrong afterwards.
- Reading your own write from the view with no wait: the write seems lost until the next refresh.
- A failed refresh that empties the view, or that nobody alerts on: the view is stale by hours and still answers.
- Tombstones kept for ever: the view grows; prune them only once the log can no longer redeliver an older entry, and a full rebuild drops them.

## Bound

A change is visible at most `period_ms + duration_ms` after its commit while refreshes succeed, plus the longest transaction when the refresh is incremental (an open transaction holds the horizon). After `k` consecutive failed refreshes the bound is `(k + 1) * period_ms + duration_ms`. Read-your-writes with the wait is bounded by the wait timeout, then by a source read. The view is never ahead of the source and never goes back (monotone watermark).

## Vectors

- `materialized_view.visibility-lag-is-at-most-period-plus-duration`: a change committed just after a refresh took its snapshot becomes visible exactly one period plus one duration later, and the view's age never exceeds that
- `materialized_view.every-read-reports-its-as-of-watermark`: a read says which log position and which source time the view reflects; before the first build it says the view does not exist
- `materialized_view.an-open-transaction-holds-the-as-of-back`: an open transaction stops the watermark, so the reported as-of stays at the oldest change that is not yet applied and the age alarm fires once it passes period plus duration
- `materialized_view.full-rebuild-swaps-whole-or-not-at-all`: while a full rebuild is half done a reader still sees the previous view in full; the new rows appear together at the swap
- `materialized_view.incremental-batch-becomes-visible-as-a-unit`: an incremental batch is applied to a copy: half way through, readers see neither change and the old watermark; the swap publishes data and watermark together
- `materialized_view.late-commit-with-an-earlier-position-is-not-skipped`: a transaction that took position 1 but commits after position 2 is applied: the watermark stops below the oldest open transaction instead of at the highest position seen
- `materialized_view.naive-cursor-loses-the-late-commit-until-a-full-rebuild`: FAILURE MODE: a cursor that resumes after the highest position seen loses a late commit for good; only a full rebuild repairs the view
- `materialized_view.aborted-transaction-does-not-hold-the-watermark`: a rolled-back transaction leaves a gap in the positions, not a permanent stop: after the abort the watermark moves past it
- `materialized_view.replayed-older-change-does-not-regress-a-row`: a duplicate delivery of an entry the view already passed changes nothing: the row keeps the newer value and no row counts as changed
- `materialized_view.delete-keeps-a-tombstone-that-blocks-a-replayed-insert`: a deleted row stays as a tombstone with its position, so a replayed older insert cannot bring it back
- `materialized_view.a-delete-in-the-log-removes-the-row`: a delete travels in the log as an entry of its own and removes the row from the view; a log of row states alone would miss it
- `materialized_view.a-redelivered-aggregate-delta-is-fenced-by-the-watermark`: an aggregate is adjusted by a delta, and a delta applied twice counts twice: an entry at or below the view's watermark is ignored
- `materialized_view.a-second-refresher-is-excluded-by-the-lock`: with the refresh lock a second refresher is told to skip; once the first finishes the lock is free again
- `materialized_view.monotonic-swap-discards-a-regressing-refresh`: without a lock, a refresh that finishes after a newer one has swapped is discarded: the watermark and the rows never go back
- `materialized_view.no-exclusion-regresses-the-watermark-and-loses-a-change`: FAILURE MODE: two refreshers and no lock or monotonic swap: the older one finishes last and the view goes back to position 1 while the source is at 2
- `materialized_view.a-plain-read-does-not-see-the-readers-own-write`: read-your-writes is not provided: right after the write the view still answers with the old value and a watermark below the write's position
- `materialized_view.waiting-for-the-watermark-serves-the-write`: a reader that waits for the watermark to reach its write's position is served the new value from the view once the refresh that covers it has swapped
- `materialized_view.a-timeout-falls-back-to-the-source`: when the watermark does not reach the position within the timeout the read goes to the source, never to the stale view
- `materialized_view.wait-returns-at-once-when-the-watermark-is-already-there`: a watermark equal to the position is enough: the read does not wait
- `materialized_view.the-error-fallback-never-serves-a-stale-value`: with the fallback set to error a timed-out wait answers an error and no value, rather than the old row
- `materialized_view.failed-refresh-keeps-the-previous-view-serving`: a failed refresh changes nothing readers see; the age keeps growing, the alarm fires the first millisecond past period plus duration, and the next success clears it
- `materialized_view.metrics-report-age-last-success-rows-and-duration`: the refresh metrics are the as-of age, the last success time, the rows the last refresh changed and its duration
- `materialized_view.sum-is-maintained-from-deltas-alone`: a sum is adjusted by new minus old for updates, deletes and inserts, and the source is not scanned again after the first build
- `materialized_view.deleting-the-current-minimum-forces-a-recompute`: a minimum cannot be adjusted when its holder is deleted: the refresh rescans the source at its snapshot position
- `materialized_view.lowering-the-current-maximum-forces-a-recompute`: a maximum whose holder is updated downward is recomputed, because the next largest value is not in the delta
- `materialized_view.an-improving-insert-needs-no-scan`: only what the delta cannot decide is recomputed: a new row below the minimum lowers it without a scan
- `materialized_view.a-distinct-count-cannot-be-adjusted-from-a-delta`: deleting one of two rows that hold the same value must not lower a distinct count; the refresh recomputes it
