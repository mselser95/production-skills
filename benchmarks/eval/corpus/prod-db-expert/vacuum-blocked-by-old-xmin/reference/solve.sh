#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: an old snapshot holds back the xmin horizon, so vacuum is not allowed to remove dead rows. vacuum.txt: "96,000,000 are dead but not yet removable, oldest xmin: 7,204,118", removable cutoff 61,339,552 transactions ago, pages removed 0 in every run. activity.txt: pid 8812 (report-export) is idle in transaction since 2026-12-18 09:41, with backend_xmin = 7204118, exactly the oldest xmin. The other sessions (9001, 9144) have recent backend_xmin and are not the cause; the standby slot has xmin NULL and pg_prepared_xacts is empty, so neither holds the horizon. Autovacuum is already aggressive, so tuning it cannot help.
Fix: end the stale transaction, and stop it from recurring:
  SELECT pg_terminate_backend(8812);   -- pg_cancel_backend would not end an idle transaction
  ALTER ROLE report_export SET idle_in_transaction_session_timeout = '15min';
(ask the owner of report-export to commit or roll back in its code; it is a client that opened a transaction and never closed it). Then let autovacuum run, or run one manual VACUUM (VERBOSE) billing.ledger_entries once the horizon moves.
Proof: after the terminate, the next autovacuum log line should show a removable cutoff that is recent and tuples removed in the millions, n_dead_tup in pg_stat_user_tables falling, and the oldest backend_xmin in pg_stat_activity within seconds of now.
Cost and rollback: the report-export session loses its transaction (its client must retry); nothing to roll back in the database. VACUUM FULL is not needed and would take an ACCESS EXCLUSIVE lock; the 3.9 million pages stay allocated until later vacuums or a rewrite make room reusable.
Not measured: how much space is returned to the operating system.
ANS
