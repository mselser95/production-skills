# DynamoDB runbook

One section per alert of `alerts/dynamodb.rules.yml` (probe series and the client-metrics contract) and of `alerts/dynamodb-cloud-unverified.rules.yml` (documentation-only names).
Every section has five parts: Symptom, First look, Likely causes, Fix, Do not.

Tools of this module, all against the EMULATOR (`ddb.py` refuses every other endpoint; there is no SigV4 client here), run from a client container on the compose network:
- the probe: `python3 dynamodb/bootstrap/probe.py --endpoint http://dynamodb:8000` prints the series this runbook names.
- the converge: `python3 dynamodb/bootstrap/apply_tables.py` (idempotent; a key-schema change is refused, never applied).
- the migrator: `python3 dynamodb/bootstrap/migrate.py` (ordered, ledgered; `--allow-destructive` only for a destructive step).
- the ledger by hand (a consistent GetItem, never a scan): `python3 -I -c 'import sys,json;sys.path.insert(0,"dynamodb/bootstrap");from ddb import call;print(json.dumps(call("GetItem",{"TableName":"app_orders_ledger","Key":{"step_id":{"S":"0001"}},"ConsistentRead":True}),indent=1))'`.

Against the real service the same reads are `describe-table`, `describe-time-to-live`, `describe-continuous-backups` and `get-item` on the ledger table through the AWS CLI or SDK
(documentation knowledge, not run here). The probe's logic, `collect()`, runs over any client; the shipped endpoint client is emulator-only (README, "Probe series").

Rules that hold in every section: never re-run a migration step whose outcome is uncertain before reading the ledger row and the real table (the actions are idempotent, but an
in-flight index change refuses a second one and a destructive step is never repeated blindly); never edit a ledger row or an applied step file to make an alert go away;
never delete and recreate a table to clear drift (deletion protection and PITR exist for this); a read that merely follows an uncertain write proves nothing about whether it landed.

## DynamoDBProbeDown

**Symptom.** `dynamodb_probe_up` is 0: the probe could not read the table, its settings or the ledger; every other state series is absent meanwhile.
**First look.** Run the probe by hand (above) and read the error; `curl`-style reachability of the endpoint; PromQL `dynamodb_probe_scrape_timestamp_seconds` for when it last worked.
**Likely causes.** endpoint or network down; credentials or an IAM change (the read needs DescribeTable, DescribeTimeToLive, DescribeContinuousBackups on the table and GetItem on the ledger); the service throttling reads; a retry budget spent.
**Fix.** Restore the endpoint or the permission, then confirm `dynamodb_probe_up` returns to 1 and the state series reappear.
**Do not.** Do not read the missing state series as healthy: with the probe down no table, index, drift or ledger alert can fire. Do not change the table to make the probe pass.

## DynamoDBProbeAbsent

**Symptom.** No `dynamodb_probe_up` series at all: the probe is not running or its output is not scraped.
**First look.** Is the probe job or the textfile collector running; does the `--out` file exist and is it fresh; the scrape target page of the monitoring system.
**Likely causes.** the probe was never deployed; the collector directory moved; the scrape job lost its target; the probe crashed on load (a step file the loader refuses prints `FAILED:`).
**Fix.** Start the probe, point the collector at its `--out` file, fix the step file the loader refuses.
**Do not.** Do not silence this alert without a replacement: it is the only signal that the five state alerts below can no longer fire.

## DynamoDBProbeStale

**Symptom.** The probe series are served but their `dynamodb_probe_scrape_timestamp_seconds` is more than 10 minutes old.
**First look.** Compare `time() - dynamodb_probe_scrape_timestamp_seconds` with the probe's schedule; look at the modification time of the `--out` file.
**Likely causes.** the scheduler stopped while an old file remained; the probe hangs on a read (its calls have a bounded budget, so a hang is outside it); clock skew.
**Fix.** Restart the scheduler or the probe; make the run write through the temp-and-rename the probe already uses.
**Do not.** Do not trust any other probe series while this fires: they describe the past.

## DynamoDBTableMissing

**Symptom.** `dynamodb_table_present` is 0: DescribeTable answers ResourceNotFoundException for the declared table.
**First look.** `probe.py` output for `dynamodb_table_present`; list the tables of the account and region (`ListTables`); read the ledger: `app_orders_ledger` rows tell whether the baseline step ever ran.
**Likely causes.** the migrator never ran in this environment; the probe points at another region, account or endpoint; the table was deleted (deletion protection was off or bypassed); a table-name typo in the declaration.
**Fix.** Check the endpoint and name first. If the table is really gone, restore from point-in-time recovery into a new table (a service operation, not drillable on the emulator) and re-point; on a fresh environment run `migrate.py`, which creates the table through the baseline step.
**Do not.** Do not run `apply_tables.py` against production to "recreate" a table that held data: it creates an empty one. Do not re-run a destructive step.

## DynamoDBTableNotActive

**Symptom.** The table exists but TableStatus is not ACTIVE for 15 minutes (CREATING, UPDATING, DELETING, ARCHIVING or INACCESSIBLE_ENCRYPTION_CREDENTIALS).
**First look.** `dynamodb_table_active` and `dynamodb_table_present` in the probe; the TableStatus and any StatusReason from `describe-table` (documentation knowledge, not run here); the ledger: is a step STARTED right now.
**Likely causes.** a migration step or manual change is in flight (UPDATING after an index or throughput change); the encryption key is disabled or its grant revoked; a delete is running. The emulator never reports a non-ACTIVE table, so this alert has no live proof here.
**Fix.** Wait for an in-flight change that the ledger accounts for; for an inaccessible key restore the key access; otherwise follow the service's own state.
**Do not.** Do not issue a second UpdateTable while one is in flight (it is refused, and a blind retry of an uncertain one can double a change). Do not recreate the table.

## DynamoDBIndexNotActive

**Symptom.** A global secondary index has been CREATING, UPDATING or DELETING for an hour.
**First look.** `dynamodb_index_active == 0` with its `index` label; `describe-table` for IndexStatus and Backfilling; the ledger: the create_gsi / delete_gsi step and its lease.
**Likely causes.** a backfill of a large table (hours is normal: raise the `for:`); a hot partition throttling the build; a delete in flight; a runner that died during `create_gsi`. The emulator shows CREATING for about a second, so the stuck case has no live proof.
**Fix.** Let a running build finish; if the ledger step is STARTED with an expired lease follow DynamoDBMigrationStuck.
**Do not.** Do not delete a CREATING index to "retry" it without reading the step state: the delete is destructive and the service allows few concurrent index changes. Do not read through the index as if it were consistent while it builds.

## DynamoDBDeletionProtectionOff

**Symptom.** The live table's deletion protection differs from the declaration (declared true).
**First look.** `dynamodb_setting_drift{setting="deletion_protection"}`; `describe-table` DeletionProtectionEnabled; who changed it (the account's audit trail).
**Likely causes.** a manual console or CLI change; an IaC run with another default; an environment declared differently from this file.
**Fix.** Re-apply the declaration: `apply_tables.py` sets deletion protection back (idempotent, it changes only what differs). Find who needed it off and give them a process, not an exemption.
**Do not.** Do not leave it off "until the maintenance ends" without a ticket and an expiry. Do not delete the table to fix the drift.

## DynamoDBSettingDrift

**Symptom.** A live setting (key_schema, billing_mode, indexes, ttl or point_in_time_recovery) differs from schemas/orders.table.json.
**First look.** `dynamodb_setting_drift` with its `setting` label (the value 1); `dynamodb_setting_reported` tells which settings the endpoint reports at all (point-in-time recovery has no series on the emulator).
**Likely causes.** a manual change; an unapplied declaration; the declaration was edited without the converge running; for `indexes`, a build or delete in flight or a missing step.
**Fix.** For ttl, billing mode and indexes run the converge (`apply_tables.py`) or add a migration step. For key_schema the converge refuses: a key schema is immutable, a change is a new table and a backfill.
**Do not.** Do not edit the declared file to match an accidental live change without deciding which is right. Do not force a key-schema change in place.

## DynamoDBMigrationStuck

**Symptom.** A ledger step is STARTED and its lease is over, never released: a runner died or stalled mid-step.
**First look.** `dynamodb_migration_steps{state="started_expired"}`; read the step row (command above): `runner`, `claim_token`, `lease_until`; the real table state the step targets (`describe-table`).
**Likely causes.** the migrator was killed (deploy, OOM, node loss); a very long index wait outlasted the lease; clock skew between runners.
**Fix.** Read the real table first: every action looks at it before it writes, so the next `migrate.py` run takes the expired claim and converges. Run it once and read its output.
**Do not.** Do not edit the ledger row or delete it. Do not run a destructive step with `--allow-destructive` to unblock; do not start two migrators by hand.

## DynamoDBMigrationFailed

**Symptom.** A ledger step is STARTED with `lease_until` 0: its action raised, the claim was released, the step is not applied and later steps wait.
**First look.** `dynamodb_migration_steps{state="released"}`; the `FAILED:` line of the last `migrate.py` run; the real table state the step targets.
**Likely causes.** a refused change (key schema, an index limit); a validation error in the step; a permission missing for the migrator role; a transient failure that outlasted the retry budget.
**Fix.** Fix the cause, then run `migrate.py` again: a released step is claimable at once and its action converges from the real table.
**Do not.** Do not mark the step applied by hand. Do not edit an applied step file to work around it: add a new step. If the failed step was destructive, re-read the table before any rerun, never rerun on a guess.

## DynamoDBMigrationPending

**Symptom.** Step files exist that the ledger has never claimed for an hour.
**First look.** `dynamodb_migration_steps{state="pending"}`; `ls dynamodb/migrations`; the migrator job's last run.
**Likely causes.** the migrator was not part of the deploy; it ran against another environment; it is waiting behind an earlier step that is stuck or failed (see those two alerts).
**Fix.** Run `migrate.py`; read each line (`applied`, `skipped`, `busy`).
**Do not.** Do not ship application code that needs a step before the step is applied. Do not run destructive steps without reading what they delete.

## DynamoDBMigrationHistoryEdited

**Symptom.** An applied step's recorded fingerprint no longer matches its file (or a file it applies, such as schemas/orders.table.json), or the ledger holds a row for a step file that was deleted.
**First look.** `dynamodb_migration_checksum_mismatch` and `dynamodb_migration_orphan_rows`; `migrate.py` prints `REFUSED:` naming the step and the file; `git log -p` for the step and schema files.
**Likely causes.** an applied step file or the schema file was edited in place; a step file was deleted; a branch deployed with another history.
**Fix.** Restore the file to what was applied and put the change in a NEW step (a history is edited by adding a step, never by changing one).
**Do not.** Do not update the recorded checksum, delete the row or re-run the step to "clear" it: the ledger is the record of what ran.

## DynamoDBClientThrottling

**Symptom.** More than 1 percent of the service's DynamoDB requests are throttled (client-metrics contract).
**First look.** `sum by (table, operation) (rate(dynamodb_client_throttled_total[5m]))` against `dynamodb_client_requests_total`; the per-operation split; the service's access patterns (README) for the operation.
**Likely causes.** a hot partition key; a burst beyond twice the previous peak on an on-demand table; under-provisioned capacity on a provisioned one; a throttled index throttling base-table writes.
**Fix.** Spread the key, smooth the burst, raise capacity or move billing mode by the README rule; confirm with the cloud alerts' series if they are wired (documentation-only).
**Do not.** Do not raise MAX_ATTEMPTS to hide throttling: retries add load. Do not retry an ambiguous write without a token.

## DynamoDBClientSystemErrors

**Symptom.** More than 1 percent of requests end in a service-side error (5xx, InternalFailure).
**First look.** `rate(dynamodb_client_system_errors_total[5m])` by operation; the service's regional health page and your own status feed; the retry ratio.
**Likely causes.** a regional service event; a rare internal failure on one partition; a transport fault counted as a system error by the client.
**Fix.** Wait for the service event; keep the retry rules (an ambiguous failure of a write retries only with a token or `idempotent=True`).
**Do not.** Do not blind-retry writes at the call site. Do not fail over by creating a table elsewhere without a backfill plan.

## DynamoDBClientRetriesHigh

**Symptom.** More than 5 percent of requests are sent again by the retry wrapper.
**First look.** `rate(dynamodb_client_retries_total[5m])` against requests; the throttling and system-error ratios for the reason.
**Likely causes.** sustained throttling the budget still absorbs; a flaky network path; a slow endpoint hitting attempt timeouts.
**Fix.** Fix the cause shown by the other two ratios; the retry bounds stay as they are.
**Do not.** Do not loosen the retry bounds (attempts, deadline) to quiet this alert.

## DynamoDBClientRetryBudgetExhausted

**Symptom.** A call ran out of its retry budget: `retry.BudgetExhausted` was raised. For a write this is an UNCERTAIN outcome.
**First look.** `increase(dynamodb_client_retry_budget_exhausted_total[10m])` by operation; the error log of the call (BudgetExhausted names the call, the attempts and the last error; `ambiguous` says whether the write may have landed).
**Likely causes.** a throttling or outage longer than the deadline; a transport fault on a write.
**Fix.** For each uncertain write read the item back with a consistent read AFTER the point where an uncertain write can no longer land, decide from that, and only then act.
**Do not.** Do not resubmit an uncertain write because a first read shows nothing: nothing right after an uncertain write proves nothing. Do not re-run an uncertain destructive migration step.

## DynamoDBClientConditionalFailuresHigh

**Symptom.** More than 20 percent of requests fail their ConditionExpression.
**First look.** `rate(dynamodb_client_conditional_check_failures_total[5m])` by operation and the access pattern that owns the operation (README access table).
**Likely causes.** optimistic-lock contention on a hot item; a replay storm of idempotency tokens; a retry loop re-sending a request whose first attempt landed.
**Fix.** Reduce contention (shard the hot item), fix the loop, or accept the rate and raise the threshold with a reason.
**Do not.** Do not remove the condition: it is what prevents the lost update and the double write.

## DynamoDBClientLatencyHigh

**Symptom.** The p99 of the client's request-duration histogram is above 250 ms for 10 minutes.
**First look.** `histogram_quantile(0.99, sum by (le, operation) (rate(dynamodb_client_request_duration_seconds_bucket[5m])))` by operation; the retry ratio (retries inflate latency).
**Likely causes.** retries and throttling; large items or large pages; a Query that reads many items before a filter; a cold connection pool or a distant region.
**Fix.** Remove the cause the retry and throttle ratios show, shrink the page or the item, or move the client closer.
**Do not.** Do not read the p99 of a low-traffic operation as a trend (few samples); do not raise the threshold before reading the retry ratio.

## DynamoDBClientMetricsAbsent

**Symptom.** `dynamodb_client_expected` is 1 (a deployment declared that a service uses this table) but no `dynamodb_client_requests_total` series: the service does not export the client-metrics contract. Silent where no client is declared.
**First look.** The service's metrics endpoint; `contract-metrics.txt` for the names and labels it must export (counters initialised to 0 at start).
**Likely causes.** the service was deployed without the metrics wrapper; the scrape job lost the service; the service is idle and exports counters only after the first request.
**Fix.** Export the contract names (zero-initialised) and check the scrape.
**Do not.** Do not set `dynamodb_client_expected` to 0 to quiet it while a service uses the table: a service that exports nothing makes the six client alerts unable to fire.

## DynamoDBCloudThrottledRequests

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). `aws_dynamodb_throttled_requests_sum` above 0 for 10 minutes.
**First look.** The exporter's scrape for the metric and its `table_name` and `operation` labels; the same question through the CloudWatch console; the client-contract throttle ratio if the service exports it.
**Likely causes.** as DynamoDBClientThrottling; plus an exporter whose label or metric names differ from the ones this rule assumes (then the rule is silent, not green).
**Fix.** As DynamoDBClientThrottling; first confirm the metric name in your exporter's output and fix the rule.
**Do not.** Do not trust a quiet alert before the name was seen in a real scrape.

## DynamoDBCloudSystemErrors

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). `aws_dynamodb_system_errors_sum` above 0 for 5 minutes.
**First look.** The exporter scrape and the service health page; the client system-error ratio.
**Likely causes.** as DynamoDBClientSystemErrors; a wrong dimension (the metric is per table AND operation; one on the table alone stays without data).
**Fix.** As DynamoDBClientSystemErrors.
**Do not.** Do not trust a quiet alert before the name was seen in a real scrape.

## DynamoDBCloudReadCapacityHigh

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). Consumed read capacity (a 60 s Sum divided by 60) above 80 percent of the provisioned read capacity for 15 minutes.
**First look.** The two series and the exporter's period; the billing mode in the declaration (PROVISIONED tables only; an on-demand table has no provisioned series).
**Likely causes.** real growth; a period other than 60 s in the exporter (the division is then wrong); an auto-scaling lag.
**Fix.** Raise capacity or the auto-scaling target, or move billing mode by the README rule.
**Do not.** Do not apply this rule to an on-demand table. Do not trust it before the series were seen in a real scrape.

## DynamoDBCloudWriteCapacityHigh

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). Consumed write capacity (a 60 s Sum divided by 60) above 80 percent of the provisioned write capacity for 15 minutes.
**First look.** As DynamoDBCloudReadCapacityHigh for writes; remember an index write counts against its own capacity.
**Likely causes.** as DynamoDBCloudReadCapacityHigh; a write-heavy backfill.
**Fix.** As DynamoDBCloudReadCapacityHigh.
**Do not.** As DynamoDBCloudReadCapacityHigh.

## DynamoDBCloudIndexWriteThrottle

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). `aws_dynamodb_write_throttle_events_sum` with a `global_secondary_index_name` above 0 for 5 minutes.
**First look.** The index label; the index's key design in the declaration; the base table's write throttle.
**Likely causes.** an under-provisioned index; a hot index partition key; a backfill.
**Fix.** Fix the index capacity or key; a throttled index throttles the base table.
**Do not.** Do not drop the index to stop the throttle without the ledger step and the access pattern that needs it.

## DynamoDBCloudReplicationLatencyHigh

**Symptom.** UNVERIFIED (names from documentation knowledge, not run here). `aws_dynamodb_replication_latency_maximum` above 60000 ms for 15 minutes. Global tables only; this module declares none.
**First look.** The receiving region label; the replica table's status.
**Likely causes.** a regional impairment; a write burst; a replica with insufficient capacity.
**Fix.** Follow the service's global-table guidance (not run here).
**Do not.** Do not enable global tables to "fix" this: the module has no design for them.
