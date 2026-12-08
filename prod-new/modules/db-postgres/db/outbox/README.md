# Transactional outbox (overlay of the database module)

An application that changes its own state and must also tell a broker has two systems to update and one
transaction. The outbox moves the second update INTO the first: the event is a row, inserted in the same transaction as
the business change, so both commit or neither does; a relay later reads committed rows and publishes them. This
overlay ships the table (forward-only migrations), the roles, a reference relay, the alerts, and the tests that attack
each guarantee against a real server. It adds nothing to the base module unless you start it with
`compose.outbox.yml`.

| Path | What it is |
|---|---|
| `migrations/0001_outbox.sql`, `0002_outbox_guards.sql`, `0003_outbox_lock_acl.sql` | the table, its three partial indexes, the autovacuum options; the three triggers that make the rules hold for every writer; who may execute the key-lock functions |
| `bootstrap/15-ledger.sql`, `outbox-roles.sql`, `16-outbox-roles.sh` | the migration ledger (schema `app_meta`, owner `app_ledger`); the relay role, the `outbox` schema, default privileges (applied through `../compose.outbox.yml`) |
| `relay/relay.py` | the reference relay (stdlib; psql session); sinks `file:`, `stdout`, `plugin:` |
| `relay/model.py`, `test_relay_model.py` | an in-memory stand-in for the table and its locks, and the relay's hermetic tests |
| `relay/live_test.py`, `mutants.py` | the cases that run against a real PostgreSQL, and the behaviour mutants of the relay |
| `observability/` | required metrics and `RUNBOOK.md`; the alert rules and their promtool tests are `../observability/alerts/outbox.rules.yml` and `outbox.rules.test.yml`, beside the database's own, so `scripts/module-rules-test.sh` runs promtool on them in CI |
| `CLIENT.md` | what the writer and the consumer must do (the example transaction is parsed by the check) |
| `../py/migrate.py`, `sqlclass.py`, `pgsession.py` | the migration runner (generic: any stream), the one SQL reader the runner and the check share, the psql session |
| `../../scripts/db-outbox-check.sh` | the static gate (parses; threat model in `db_outbox_check.py`) |
| `../../scripts/db-outbox-live.sh` | the live lane: the suite, `--mutants` |

## Start

```
docker compose -f compose.yml -f compose.outbox.yml up -d          # adds the relay role and its secret
python3 -I -B py/migrate.py --stream outbox --dir outbox/migrations --psql-argv-json '[...psql argv as app_migrator...]'
python3 -I -B outbox/relay/relay.py --psql-argv-json '[...psql argv as app_outbox_relay...]' --sink file:/var/lib/events.jsonl --retention-seconds <n>
```

Create `secrets/db_outbox_relay_password` from the `.example` like the other secrets.

### Existing cluster (bootstrapped without the overlay)

The init hooks only run on an EMPTY data directory, so a running cluster takes three ordered steps, as the superuser for
1 and 2, then as `app_migrator` for 3 (`scripts/db-outbox-live.sh --upgrade` runs exactly this against a cluster started
without the overlay, then the grant, writer, relay and runner cases):

1. `psql -v ON_ERROR_STOP=1 -d app -f outbox/bootstrap/15-ledger.sql` (the migration ledger and its role);
2. `printf '%s\n%s\n' "$pw" "$pw" | psql -v ON_ERROR_STOP=1 -d app -f outbox/bootstrap/outbox-roles.sql` (the relay role with its password on stdin
   twice, the `outbox` schema and its default privileges; BEFORE the migrations, so the table is created with the right grants);
3. the runner for stream `outbox`.

Order matters: the runner needs the ledger, and the table must be created after the default privileges exist. Both SQL files
are idempotent.

### Changing the hot table later

A migration that adds an index to a populated, busy table must not hold a lock for the whole build, and the module's migration lint
(which `db-outbox-check.sh` now runs over `outbox/migrations`) requires `CONCURRENTLY` and a `lock_timeout`. A transaction cannot hold
`CREATE INDEX CONCURRENTLY`, so the runner supports a file whose FIRST line is `-- migrate:no-transaction`: `SET lock_timeout` / `SET statement_timeout` lines (duration values only) and
exactly one `CREATE [UNIQUE] INDEX CONCURRENTLY IF NOT EXISTS <name> ON [ONLY] <schema>.<table> ...` (name and `IF NOT EXISTS` required, unquoted names, schema `app` or `outbox`; parsed token by token by `sqlclass.parse_concurrent_index`, with no path from a refused statement), run outside a transaction and recorded in the ledger only after
the index is valid. A build that died leaves an INVALID index; the next run drops it and rebuilds (live case
`runner_builds_an_index_on_a_populated_outbox_under_a_concurrent_writer_and_recovers_an_invalid_one`, with a writer running). Other
statements stay transactional. A later migration may `CREATE OR REPLACE` a guard function (it needs no marker): the static check
judges the LAST definition of each guard, so a weaker redefinition turns it red. psql variables (`:name`, `:'name'`) are refused
in migrations because psql would interpolate them.

The runner takes ONE session advisory lock (`hashtext('app_meta.schema_migrations')`) per run, not one per step, and a writer never waits on it: writers take the per-key
lock of the outbox, a different id. Measured on the pinned server, a six-migration stream (three transactional, two `CREATE INDEX CONCURRENTLY` over 100,000 outbox rows, one
repeat run that found both indexes already built and compared them): one acquisition per run (counted in the server log), held for the run (0.35 s fresh, 0.17 s repeat), a concurrent
writer committed 17 and 8 inserts with a worst latency of 25 ms and 4 ms and no error. Nothing here batches steps under one lock because nothing takes it more than once.

### Claim cost, measured

The poll reads a partial index of heads, so a claim of 100 rows costs the same whatever the data (live cases `claim_is_bounded_*`,
`hot_key_backlog_*`; bounds asserted: under 5000 buffers and 500 ms; measured on PostgreSQL 18.7): 200,000 distinct one-row keys 108 buffers,
0.3 ms; one key of 50,000 rows plus 200 keys 108 buffers, 0.3-0.7 ms; a 50,000-row hot key first in txid order with 200,000 keys behind
it 110 buffers, 0.3 ms. The two designs it replaced cost 150,000+ buffers and 1.2 s (a NOT EXISTS per candidate, hot key) and 1,600,000
buffers and 3.4 s (a recursive walk over every key, 200,000 keys): both are mutants that must turn those cases red. Heads that are backing
off stay in the index until published or poisoned: 200,000 of them cost 3,291 buffers and 35 ms per claim (sequential scan).

### The head flag, the key lock, and what a writer-held key costs

`head` is maintained by triggers and protected three ways: the insert guard sets it under the key's advisory lock; `promote_head` takes the SAME lock
first (one SQL derivation, `outbox.lock_key`, used by the guard, the promotion and the relay), so a promotion waits for an open writer of
the key and then sees its row, and a writer arriving after a publish sees the row published and becomes head (the lost-promotion interleaving,
which left a key stuck for ever, is live case `lost_promotion_a_publish_racing_an_open_writer_…`); a UNIQUE partial index allows one head per key;
and `guard_update` refuses a direct change of `head` unless it comes from a nested trigger (`pg_trigger_depth() >= 2`: the promotion runs one
level deeper than any role's statement, and a role cannot create triggers) or from the table owner repairing it (RUNBOOK, OutboxHeadlessKeys).
The relay exports `outbox_headless_keys` (keys with unpublished rows and no head) every `--invariant-seconds`; the alert pages on it.

Cost of a writer holding a key, and the order that costs least. The relay publishes to the sink FIRST and marks after, so its mark must not wait for
a writer: `PgStore.finish` tries each key's lock (`outbox.try_lock_key`, never waits, so no relay-writer or relay-relay deadlock) and marks only the keys
it got. A key whose writer is still open stays unpublished and its row is delivered again (a duplicate with the same `dedup_key`, never a loss) while the
rest of the batch commits and other keys flow (live case `a_key_held_by_an_open_writer_…`; counter `outbox_relay_key_busy_total`).

The alternative, taken on review, is to try-lock BEFORE publishing and skip a busy key this cycle (no duplicate at all). It was measured and rejected
(live case `a_writer_of_a_claimed_key_is_not_delayed_by_a_slow_sink`, a sink that takes 3 s per message, mutant `lock-held-across-the-sink`): the lock would
then be held from the claim to the commit, across the sink call, and a writer that inserts into a claimed key waits for it. Measured on 18.7:

| order | a writer inserting into the key the relay has claimed, during a 3 s sink call |
|---|---|
| publish, then try-lock at the mark (shipped) | 0.005-0.009 s, no error |
| try-lock at claim, held across the sink | failed after 2.01 s: `canceling statement due to lock timeout` (the writer's 2 s `lock_timeout`), its whole business transaction rolled back |

A duplicate delivery is something the consumer already has to tolerate; a business transaction that fails because an event sink is slow is not.
What shipped instead bounds the duplicates. A key whose writer stays open is delivered again after a per-key backoff, `--busy-backoff-base`
(1 s) doubling per consecutive busy mark of the key up to `--busy-backoff-cap` (30 s): the delay is written to the head row's `next_attempt_at`
(`attempts` is not touched, so this never poisons a row), so the claim itself skips the key, every relay honours it, and a relay that restarts
forgets nothing but the doubling (its next busy mark starts again at the base delay; the in-memory map is bounded and cleared past 10,000 keys).
With a writer open for 3.5 s the key's head is delivered 3 times (at about 0, 1 and 3 s); the unbounded behaviour it replaces delivered it 1,208 times
(live case `a_key_held_by_a_writer_that_stays_open_is_republished_at_most_once_per_backoff_window`, red on the previous release). The alert `OutboxKeyBusy`
fires on the RATE of `outbox_relay_key_busy_total` and the runbook section of that name has the query that names the backend holding the key.
A writer that inserts several keys must lock them in a fixed order (sort them): opposite orders deadlock, and the server aborts one with `deadlock detected` (live case).

The mark's lock statement reads the batch rows first (a MATERIALIZED CTE, ordered by key) and only then tries each key's lock. The previous
statement `WHERE id = ANY(..) AND try_lock_key(key)` relied on the planner testing the id first: on PostgreSQL 18.7 with index and bitmap scans disabled
it did so (40 and 600 ids, default and 0.0001 function cost: the reviewer's plan could NOT be reproduced), but a statement with the same two conditions in
the other textual order held advisory locks on all 1,200 keys of the test table until commit (mutant `lock-before-id-test`), so the safety rested on an
evaluation order nothing promises. The explicit form is kept as defence.

### Upgrading

From the previous release (migrations 0001 and 0002 applied, commit ce80fda1) the runner applies exactly one migration, `0003_outbox_lock_acl.sql`: the
key-lock WRAPPERS `outbox.lock_key` and `outbox.try_lock_key` were executable by PUBLIC. 0003 revokes that and grants EXECUTE to the relay role only (the mark's try-lock, and the promote
trigger that runs as the role that marks); the writer role needs no grant because the insert guard is SECURITY DEFINER and takes the lock as its owner, and the function owner (the migrator,
which repairs a key under its lock) holds it as owner. That alone is NOT access control on the lock (see "Who can hold a key's lock": the built-in advisory functions are public): re-run
`outbox-roles.sql` (step 2 of "Existing cluster") to revoke those. Live cases `lock_functions_are_not_callable_by_public_…` (the exact ACL and
a denial per role) and `upgrade_from_the_previous_release_closes_the_lock_acl_…`; `db-outbox-live.sh --upgrade` stops the setup at 0002 and applies 0003 through the runner.
Roll the relay AFTER the migration: the new relay calls nothing the old ACL forbids, but the migration is what closes the hole.

### Upgrading from an earlier draft

Migrations 0001 and 0002 were edited in place while unreleased. A database that applied an earlier draft is refused by the runner
(`checksum: ... changed after it was applied`) and must be rebuilt (drop the `outbox` schema and the `outbox` rows of `app_meta.schema_migrations`, then run
the runner again); after release a change is always a new migration.

### Who can hold a key's lock

A key's lock is a transaction-scoped PostgreSQL advisory lock (`pg_advisory_xact_lock(outbox.key_lock_id(key))`). Revoking the `outbox.lock_key` wrapper (0003) hides nothing by
itself: the built-in advisory functions are executable by every role, `key_lock_id` is a public hash anyone can compute, and so a role that can connect could run
`pg_advisory_xact_lock(outbox.key_lock_id('k'))` (or the hash by hand), hold it, block that key's writers (their 2 s `lock_timeout`, then a rolled-back business
transaction) and make the relay report the key busy for ever (live case `a_role_cannot_take_a_keys_lock_through_the_built_in_advisory_functions`, red before the change).
The control is `bootstrap/outbox-roles.sql`: the sixteen built-ins that TAKE an advisory lock (`pg_[try_]advisory_[xact_]lock[_shared]`, both the `bigint` and the
`integer, integer` signatures; the unlock functions only release the caller's own) are revoked from PUBLIC in the application database and granted back to exactly the relay
(`pg_advisory_xact_lock(bigint)`, `pg_try_advisory_xact_lock(bigint)`: the mark's try-lock and the promote trigger) and the migrator (those, plus `pg_advisory_lock(bigint)`, which the
migration runner takes for the whole run; the migrator also owns the definer insert guard and repairs keys under the lock). Superusers are unaffected. What I checked: the ACL of a
`pg_catalog` function is per database, so the revoke is per-database-effective (`template1` is not touched); `pg_dump --schema-only` on the pinned server DOES print it
(`REVOKE ALL ON FUNCTION pg_catalog.pg_advisory_lock(bigint) FROM PUBLIC;` and the grants; live case `pg_dump_schema_only_carries_the_advisory_lock_revoke`), so a dump-and-restore
keeps it, and a cluster built from the overlay's init hooks gets it at first boot; `db_outbox_check.py` rule ROLES requires all 16 revokes and exactly those grants. Nothing else in
the module takes advisory locks (the live and selftests only through those roles). A major upgrade by `pg_upgrade` carries catalog ACLs of this kind through `pg_init_privs`/the dump;
this was not exercised here.
What it costs: an application that uses advisory locks of its own in the same database now needs its own grant on the function it uses
(`GRANT EXECUTE ON FUNCTION pg_catalog.pg_advisory_lock(bigint) TO app_rw`) and must keep its lock ids out of the outbox's id space (a 64-bit hash of the key: unguessable by accident,
not by intent). Advisory locks stay cooperative: any role you grant them to can stall a key. Detection is unchanged: the `OutboxKeyBusy` alert and the holder query in the RUNBOOK.
An existing cluster at the previous release gets this by re-running step 2 of "Existing cluster" (`outbox-roles.sql`, idempotent), not by a migration: a migration runs as the migrator, which may not
change `pg_catalog` ACLs.

**Detecting a missing or reopened revoke.** Nothing in the migrations can notice that `outbox-roles.sql` was never applied (it is superuser work), that a later
`GRANT ... TO PUBLIC` reopened a function, or that a role added since carries the grant through a membership. `psql -X -v ON_ERROR_STOP=1 -f outbox/bootstrap/outbox-acl-check.sql`
(any role that can read the catalogs; `-v relay_role=... -v migrator_role=...` when they are not named `app_outbox_relay` / `app_migrator`) asks the server: it lists every
`pg_catalog` function matching `^pg_(try_)?advisory_(xact_)?lock(_shared)?$` (all overloads, so a new one is covered without an edit), every non-superuser, non-`pg_*` role that can log in with CONNECT on the database, or be reached by `SET ROLE` from such a non-superuser login role (`pg_has_role(login, role, 'SET')`: true for a membership
`WITH SET TRUE` even without inheritance, false for `SET FALSE`, and it follows a chain of groups; the PR #178 demonstration stalled keys from read-only, monitor and backup roles) or
has DELETE, TRUNCATE or a column-level INSERT or UPDATE on a table of the `outbox` schema, and tests `has_function_privilege(role, function, 'EXECUTE')`, which follows inheritance and PUBLIC. Allowed: what `outbox-roles.sql`
grants, nothing more; the roles that legitimately hold functions are printed as `role X may execute f (allowed by design)`, never skipped silently. A violation prints `role <name> can execute <function> (via PUBLIC | a direct grant | membership of <group>)` and the script exits 3; it also fails when it
found fewer than 16 functions or no role (it checked nothing). Run it after the migrations and after every change of roles or grants (a deploy step, or a periodic job).
Live case `the_acl_check_passes_after_the_bootstrap_and_names_the_role_and_function_when_a_lock_is_open` proves it on the pinned server: it passes after the bootstrap, names
every writer and every one of the 16 functions when they are PUBLIC's again (the state of a database that never ran the revoke), names one overload granted to PUBLIC later, a read-only or monitor role handed a function (directly or through a group), a role whose only outbox right is a column-level INSERT or UPDATE, a group reachable by SET ROLE only (INHERIT FALSE, SET TRUE; passes with SET FALSE; a two-level chain),
a role that inherits the grant through a group (and passes again with `WITH INHERIT FALSE` or without the membership), and a new writer holding a function directly.
A holder reached only by `SET ROLE` is reported as `... (via a direct grant; reachable by SET ROLE from <login role>)`. Not covered: a group that holds a function and that no login role can reach yet (it appears when a membership is granted, so run the check after role changes), superusers, and a role that can write the outbox only through a SECURITY DEFINER function of another schema.

### The headless probe

`outbox_headless_keys` (keys with unpublished rows and no head) is computed by a statement that reads every unpublished row. It is O(backlog) by nature: at
200,000 unpublished rows it takes 3,279 buffers and 97-173 ms (temp spill of the grouping included) for the shipped shape. An index-served anti-join
(`DISTINCT key ... NOT EXISTS` a head) cost 2,262-6,558 buffers and 133-190 ms, the difference of two counts (keys with unpublished rows minus heads) 6,558 buffers and
158-194 ms, a recursive walk over the distinct keys 1.2-1.6 million buffers and 1.9-2.3 s (0.2 ms for one hot key but ruinous for 200,000 keys): none is
cheaper where it matters, so the query is unchanged and the probe is bounded instead. It already ran on its own slow cadence, independent of the stats refresh
(`--invariant-seconds`, 60 s). It now also runs in its own transaction under its own statement timeout (`--invariant-timeout-seconds`, 5 s): a probe that
exceeds it is skipped, counted in `outbox_relay_invariant_skipped_total` (alert `OutboxInvariantProbeSkipped`) and logged, never a failed cycle, and the gauge keeps its
last value. Live case `headless_probe_sees_a_planted_headless_key_…`: 200,003 rows, a headless key planted through the owner path, the gauge reads 1; with a 1 ms timeout
the relay keeps running and the skip counter moves.

### SECURITY DEFINER and the guards

The insert guard must read the key's maximum seq and the writer role has no SELECT, so `outbox.guard_insert` is `SECURITY DEFINER`. Migrations
may create a definer function only by name from `sqlclass.DEFINER_ALLOWED` (today exactly `outbox.guard_insert`), with exactly
`SET search_path = pg_catalog, pg_temp` read structurally from the header tokens, a dollar-quoted body, and the migration revokes
EXECUTE from PUBLIC on it (`db_outbox_check.py` rule GUARDS requires that statement; a schema-level default REVOKE cannot, live-tested).
The guard refuses an insert under REPEATABLE READ or SERIALIZABLE (the maximum it reads could predate the lock wait). One transaction
that inserts several keys takes their locks in insertion order: two such transactions in opposite orders deadlock and the server
aborts one with `deadlock detected`; a writer inserting several keys sorts them by key first.

### An existing index that is not the file's

A no-transaction migration builds its index CONCURRENTLY and, if a VALID index of that name already exists (a run died after the build), records the file
instead of building again, but only when the existing definition is what the file would create. The runner asks the server: it builds the file's statement on an
empty scratch copy of the table inside one rolled-back transaction and compares both definitions as `pg_get_indexdef` prints them (from `USING` on, and the
uniqueness prefix). An implicit `USING btree`, default operator classes, `ASC NULLS LAST`, quoting, case, the cast and parentheses of a predicate and schema-qualified
operator classes are therefore equal; another column, column order, predicate, uniqueness, access method, operator class, collation, ordering or NULLS, `INCLUDE` or
storage parameter is refused loudly with both definitions (live case `runner_index_match_accepts_harmless_spellings_and_refuses_every_real_difference`: 9 harmless
spellings accepted, 14 real differences refused; the previous comparison decided 9 of those 23 wrongly: it refused 3 harmless spellings (a file that names `btree`, an operator class, `ASC NULLS LAST`) and accepted the 6 real differences that
`pg_get_indexdef(oid, n)` does not print: descending, NULLS FIRST, operator class, collation, INCLUDE, storage parameters). The operator's way out is in the RUNBOOK
(section "An existing index is not the one a migration file creates"): inspect with `pg_get_indexdef`, `DROP INDEX CONCURRENTLY`, run again, or rename the file's index.
The probe needs `CREATE` on the schema (the migrator has it) and fails closed, saying why, when it cannot run.

### The runner is outbox-scoped in this pass

`db/py/migrate.py` is generic (`--stream`), but its ledger is created only by the overlay (`15-ledger.sql`), so the base module
does not ship a working migration layer yet. Moving the ledger into the base means putting it in `bootstrap/roles.sql` (or a
new init file mounted by `compose.yml`), and `scripts/tests/db-observability-selftest.sh`'s backup text check
refuses that today: it forbids dollar-quoted blocks in `roles.sql` and any new statement that names `app_backup`. That check
would have to learn an allowlisted ledger section first; it is deliberately closed and was not loosened here.

## What is guaranteed, and what is not

| Guaranteed | Because |
|---|---|
| The business row and its event commit or roll back together | one transaction; the live cases roll back, fail the outbox INSERT, and kill the writer between the two statements |
| An event is **never lost** once committed | the relay marks a row only after the sink acknowledged it, in the transaction that holds the row lock; a crash anywhere rolls the mark back |
| Delivery is **at least once**: a crash between the sink's ack and the mark delivers the row again, with the same `dedup_key` | live case: the relay is SIGKILLed with the message on disk and nothing marked; the restart delivers it again |
| Two relays never take the same row, and neither waits for the other | `FOR UPDATE SKIP LOCKED`; live case: the second relay runs while the first holds its locks |
| Events of one `key` are published in `seq` order | only a key's `head` row (its earliest unpublished row, a flag the table's triggers keep: set at insert, moved when the head is published or discarded) is claimable |
| The relay never publishes a row from a transaction that started after one still open | the horizon rule below |
| Rows that were never published are not deleted | the cleanup's predicate, and a trigger that refuses the DELETE for anyone |
| A row that cannot be delivered parks its own key, not the others | attempts, backoff, `poison` state, a metric and an alert |

| NOT guaranteed | What to do |
|---|---|
| **Exactly once.** The same event can reach the sink twice | the consumer dedupes on `dedup_key` (CLIENT.md) |
| **Global order, commit order or id order.** The promise is per key; the horizon rule below governs eligibility, NOT publish order | do not build on the order of different keys |
| Latency while any transaction is open | one long transaction anywhere stalls publishing of newer rows until it ends |
| A single hot key's throughput | one row per key is published per batch (head of line) |
| A sink that hangs for long | keep the sink's own timeout well below the relay role's `idle_in_transaction_session_timeout` (60 s): the server ends a longer batch transaction, the mark is lost, the batch is delivered again |
| Delivery to a consumer that was not yet listening | that is the broker's job |

### Why a sequence is not commit order, and what the relay does about it

`id` is an identity column. Ids are handed out when a row is INSERTED; transactions COMMIT in any order. Transaction A
inserts id 5 and stays open; transaction B inserts id 6 and commits. A relay that remembers "the highest id I published"
publishes 6, moves its cursor past 5, and when A commits 5 is behind the cursor: lost, silently. A relay that has no cursor
and just takes unpublished rows would still publish 6 before 5, reversing two events.

So the relay has no id cursor, and it only reads rows whose inserting transaction (`txid`, an `xid8` the table forces
from `pg_current_xact_id()`) is older than every transaction still running (`txid < pg_snapshot_xmin(pg_current_snapshot())`),
ordered by `(txid, id)`. Everything older than a claimed row has finished, so no row BECOMES eligible after a row with a higher `(txid, id)` was claimed. That is eligibility, not a publish order (see the first bullet).
Rows from a transaction that is still open, and every row newer than it, wait. Honest consequences, each one tested live:

- Eligibility follows `(txid, id)`, not id: a transaction that took its transaction id first can have the larger id
  (`commit_order_overall_order_is_txid_then_id_not_id`). **Publish order across rows is NOT monotone**: head-of-line (one row
  per key per batch) and retries mean K/seq 1 (txid 100), K/seq 2 (txid 101) and J (txid 102) reach the sink as 100, 102, 101
  (`publish_order_is_not_monotone_in_txid_head_of_line`). A consumer must not keep a txid or id high-water mark: it would drop events.
- Two transactions that write the same key can have their transaction ids in the opposite order of their commits (the
  second to take a lock may have had the lower txid). That is why per-key order is not taken from `txid`: it comes from
  `seq`, assigned by the writer while it holds the aggregate's row lock, and the claim refuses a row while an earlier
  `seq` of the same key is unpublished (`per_key_order_the_earlier_seq_in_the_later_transaction_still_goes_first`).
- A transaction left open for an hour stops publishing for an hour (the lag alert fires; the runbook says how to find it).
  This is the price of not losing or reversing events with a polling relay. The alternative that reads the commit log
  (logical decoding) sees commits in commit order and has no such stall, at the operational risk described below.

### Delete-on-publish or a marker: a marker, and what it costs

Rows are marked (`published_at`) and deleted in bounded batches after a retention you choose
(`--retention-seconds`, no default: it should exceed any replay and dedup window you rely on). A marker keeps a window for
inspection and replay; delete-on-publish is cheaper. The cost of the marker: every event is inserted, updated once and
deleted, and the update is not HOT (`published_at` is in an index predicate), so each publish writes new entries in
the full indexes. Dead tuples are part of the design, so migration 0001 sets storage options that make autovacuum
run when about 1% of the table is dead and not wait on the global cost delay, the partial indexes keep the relay's poll
small however many published rows remain, and the alert `OutboxTableBloat` says when that is not enough. The numbers are starting points; measure
yours. Dead rows are held back from vacuum by any session holding a snapshot (`backend_xmin`, even a read-only one), by a prepared transaction and by a replication slot's `xmin`. Only sessions that hold a transaction id (`backend_xid`, writers) and prepared transactions also stall PUBLISHING; a replication slot does not: it holds vacuum back, not the relay's horizon.

### Roles

| Role | Outbox table | Elsewhere |
|---|---|---|
| `app_rw` (the application) | INSERT only: it cannot read, update or delete an event, and cannot set a bookkeeping column (the trigger forces them) | its usual rights |
| `app_outbox_relay` | SELECT, UPDATE, DELETE; UPDATE can change only the delivery columns, DELETE only a published row (triggers) | nothing: no access to the `app` schema, the ledger or any business table |
| `app_backup` | SELECT (a dump) | |
| `app_ro`, `app_monitor` | nothing | |
| `app_migrator` | owns what it creates (it builds the table) | |

Privileges are default privileges on the `outbox` schema, so no migration holds a GRANT (the runner refuses them). The live
suite checks the exact grant set in both directions and a denied statement for each role.

## Outbox, change data capture, or a queue table

The outbox is the choice when the event is a business message (not a mirror of rows) that must leave the database with
the change, and the volume is one polling relay's worth. See the decision cards `queue-in-the-database` (a table as the
queue, and its ceiling), `change-data-capture` (a relay that reads the commit log instead of polling: commit order,
no polling load, but a replication slot that retains log files until it is consumed and needs `wal_level = logical` and a
retention cap), `idempotency-and-retries` and `exactly-once-read-process-write` (why the consumer dedupes).
Use the **queue table** (claim, work, mark in one database) when the work happens inside the same database and no
broker is involved. Use **CDC** when throughput or latency outgrows polling, or when many consumers want the table's
changes. This module does not ship the CDC variant (below).

## Measured here (PostgreSQL 18.7, the module's pinned image; python 3.14.4 and PyYAML 6.0.2 in the CI image)

The live lane starts the module's own compose stack with this overlay: `scripts/db-outbox-live.sh` runs every case of `live_test.py` (split with `--cases` to stay under
two minutes per command) and `--mutants` the behaviour mutants listed by `relay/mutants.py` (twenty), each a patched copy of the relay, a migration or the runner that must turn one named live
case red after an unpatched copy of the same case ran green. Besides the first five (`mark-before-publish`, `no-skip-locked`, `cleanup-without-published-predicate`,
`order-by-id-without-horizon`, `no-head-of-line`): `lock-before-id-test`, `lock-held-across-the-sink`, `no-busy-backoff`, `headless-probe-without-timeout`, `lock-functions-left-public`,
`index-compare-accepts-any-index`, `index-compare-whole-definition`, and `promote-without-key-lock-stress`: the stress case (writers that hold their transaction open across a relay
cycle, two relays, an operator thread discarding heads by marking them published, the cleanup) is red against the lock-removed promotion in every run it was tried (8 of 8; before the
change it was green in 8 of 8, because the relay's own try-lock stands in front of the promotion and only a mark that does not go through the relay reaches the trigger unprotected). The hermetic selftest
(`scripts/tests/db-outbox-selftest.sh`) breaks every rule of the static check and asserts correct variants stay green.

## Threat model

The gates guard against mistakes and drift: an edited migration, a widened grant, a dropped predicate, a deleted test.
They do not stop someone who rewrites the gate. The relay role can read every payload and mark any row; keep it off
application hosts that do not need it. The `app_migrator` role owns the table and can read payloads (a DDL role for the
deploy pipeline, not for a service). Payloads can hold personal data: the same retention and erasure obligations as
the business table apply to the outbox.

## Not done

- **The Redis/Valkey Streams queue** (a later pass).
- **A logical-decoding / CDC relay**: no publication, slot, `wal_level` change, slot-lag alert or conf rule. The base
  `postgresql.conf` does not set `wal_level` (the server default, `replica`, applies).
- **Partition rotation** for a table beyond what batch deletes can keep up with: batch deletion only.
- **LISTEN/NOTIFY wake-ups**: the relay polls (`--poll-seconds`); NOTIFY would only shorten the sleep.
- **Several events per key per batch**: one head row per key per cycle.
- **Production sinks** (Kafka, NATS, SQS): a sink is a class with `publish(msg)`; only a file, stdout and test sinks ship.
- **A relay container image and a Prometheus scrape of the metrics file** (the textfile is written; serving it is yours).
- The overlay's live suite runs against the module's pinned Timescale image too (`db-outbox-live.sh --variant timescale`: `timescale/timescaledb:2.32.1-pg18`, its own conf with
  `timescaledb` preloaded, extension 2.32.1 asserted by case `the_server_is_the_variant_the_run_asked_for_…`; 47 of 47 cases passed, no difference found). NOT done: the outbox table as a
  hypertable (it is a plain table on both images), the Timescale variant's mutants and `--upgrade`, and `db-bootstrap-test.sh --variant timescale` with the overlay mounted.
- A hang was observed ONCE (the control of mutant `index-compare-whole-definition` ran past the 110 s cap at host load around 175; one rerun passed in 26 s): cause unknown, thought environmental
  (a stalled `docker exec`/psql start); the runner's database waits are bounded by the migrator role's 5 s `lock_timeout` and the session timeout, and no database wait unbounded by those was found.
  If it recurs, capture `pg_stat_activity`, `pg_locks` and the harness process list before killing anything.
- The relay's metrics file is not scraped here, so the two new alerts are proven by promtool on synthetic series (firing and quiet cases, both turn red when the rule is broken) and the
  counters by live cases; no end-to-end alert delivery was run.
- The duplicate-delivery bound is per key and per relay process: N relays that each find the same busy key still publish once each per window (the delay in `next_attempt_at` is shared, the
  race between two relays claiming the same head in one instant is not), and a relay restart forgets the doubling (see above).
