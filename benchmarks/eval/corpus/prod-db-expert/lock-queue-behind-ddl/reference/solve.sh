#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a lock queue, not load. pid 20417 (reports) has been "idle in transaction" for 47 minutes after a plain SELECT, so it still holds AccessShareLock on accounts.
The deploy's ALTER TABLE (pid 31022) needs AccessExclusiveLock, so it waits for that session: locks.txt shows granted = f and pg_blocking_pids(31022) = {20417}.
Every later request, even a read, queues behind the waiting ALTER because lock requests are served in order: pg_blocking_pids(31440) = {31022}. The 212 omitted api sessions are the same queue. The root blocker is 20417, the ALTER is only the cork.

Right now: end the idle session, not the API sessions:
  SELECT pg_terminate_backend(20417);
It is idle in transaction, so it holds no running statement; the cost is that its open transaction rolls back (a report job that must retry) and its client sees a closed connection. The ALTER then acquires the lock and the queue drains (the ADD COLUMN with a constant default is a metadata change on PostgreSQL 18, so the exclusive lock is short).
If that session cannot be ended, cancelling the ALTER with pg_cancel_backend(31022) also unblocks the queue immediately, at the cost of a failed deploy that is retried.
Check afterwards: SELECT pid, wait_event_type, state FROM pg_stat_activity WHERE wait_event_type = 'Lock'; should return no rows.

Prevention: the deploy session should run SET lock_timeout = '3s' (and retry) so DDL gives up instead of corking the table; set idle_in_transaction_session_timeout (for example '60s') for the reports role, and fix the client that leaves the transaction open.
ANS
