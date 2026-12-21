#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: a range UPDATE under REPEATABLE READ takes next-key (gap) locks, and two workers then block each other on the INSERT. deadlock.txt: both transactions hold lock_mode X on idx_venue_starts (the next-key locks left by UPDATE slots ... WHERE venue_id = 31 AND starts_at BETWEEN ... on that non-unique index) and each waits for "lock_mode X locks gap before rec insert intention" for its own INSERT into venue 31's range. A gap lock held by one transaction does not conflict with another's gap lock, but it blocks the other's insert intention, so the two transactions wait in a cycle (Innodb_deadlocks = 1,482 in 24 h).
Fix: stop taking gap locks for this unit of work by running it at READ COMMITTED, which locks only the matching rows (safe here: binlog_format is ROW):
  SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;   -- before START TRANSACTION, in the booking workers' connection setup for this job
Keep a retry on error 1213 in the worker; a deadlock is still possible but rare.
Proof: re-run the workload and compare: Innodb_deadlocks should stop growing, SHOW ENGINE INNODB STATUS (LATEST DETECTED DEADLOCK) should stop updating, and performance_schema.data_locks during the UPDATE should show only REC_NOT_GAP row locks, no GAP or next-key (X) entries on idx_venue_starts.
Cost and rollback: no DDL and no restart; a session-level setting. READ COMMITTED allows non-repeatable reads inside the transaction, so check that the workers do not read the same slot twice and expect a different answer. Roll back by removing the SET statement. Leave the timeout and deadlock-detection settings alone; they would only hide the cycle.
Not measured: the real slot-count distribution per venue.
ANS
