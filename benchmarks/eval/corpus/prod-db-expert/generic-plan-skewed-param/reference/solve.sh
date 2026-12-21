#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'ANS'
Root cause: after five executions the plan cache switched this prepared statement to a GENERIC plan. A generic plan is built without the parameter value, so it cannot see that tenant_id is skewed: pg_stats says tenant 1 owns 62 percent of 60 million rows, but the generic estimate uses n_distinct = 4800 (about 12,500 rows per tenant) and an ORDER BY id LIMIT 50 walk of invoices_pkey looks cheap. For tenant 1 that plan is Index Scan using invoices_pkey with Rows Removed by Filter: 29,417,331 and 9188 ms, while the first five custom plans (Bitmap Heap Scan, 640 ms) were far better. pg_prepared_statements shows generic_plans = 41, custom_plans = 5. Tenant 7 is fast under either plan, which is why only the big tenant complains.
Fix (no schema change, reversible): make the role the application uses plan with the real parameter:
  ALTER ROLE app_billing SET plan_cache_mode = force_custom_plan;
or SET plan_cache_mode = force_custom_plan for the session or per transaction (SET LOCAL). New sessions pick up the role setting.
Alternative: turn server-side prepare off in the driver; that costs planning on every call for all tenants.
Proof: reconnect, EXPLAIN (ANALYZE) EXECUTE q(1) several times, compare Execution Time and confirm the plan is the custom one every time; watch generic_plans in pg_prepared_statements stop growing.
Cost: planning time on each execution (sub-millisecond here). Rollback: ALTER ROLE app_billing RESET plan_cache_mode.
Not measured: whole-application throughput.
ANS
