<!-- sql-parse -->
# PostgreSQL major-version upgrade: methods, statistics, rollback, verification

Same procedure as `SKILL.md`: evidence, cheapest and most reversible method first, proof. Written against the pinned major (18; `db-postgres`, 18.7). `seen:` = produced on the pinned image in one container (two clusters of 18.7 on loopback, `pg_upgrade` run 18.7 to 18.7 as a REHEARSAL of the mechanics: it proves what the tool does with statistics, extensions and sequences, NOT what changes between two different majors); `doc:` = from the PostgreSQL 18 `pg_upgrade` page, not run. A real major jump (for example 17 to 18) adds incompatibilities the pinned server cannot show: read the target version's release notes for removed features and changed defaults, and say that was not done here. The module ships no replica and one Timescale variant: an upgrade of a deployment is a change plan for the owner (`prod-spec`), this file supplies the technical content.

## Choose the method

| Method | What it needs | Downtime | Rollback |
|---|---|---|---|
| Dump and restore (`pg_dump`, then restore into a new cluster) | space for the dump, time proportional to data size, a write freeze for a consistent cut | the whole copy | the old cluster is untouched: keep it |
| `pg_upgrade` copy (default) | new binaries beside old ones, free disk for a second copy | the run (proportional to copy size) | `doc:` old cluster stays usable; restart it |
| `pg_upgrade --link` | same filesystem for both data directories | short (links, not copies) | `doc:` safe only until the new cluster is started: before that, remove the `.old` suffix `pg_upgrade` put on the old cluster's `pg_control` file and restart the old one; after the new cluster ran, the old cluster is unsafe and only a BACKUP restores |
| `pg_upgrade --clone` / `--copy-file-range` | `doc:` reflink-capable filesystem (Btrfs, XFS with reflinks, APFS) for clone | short | `doc:` the old cluster stays usable |
| `pg_upgrade --swap` | `doc:` same filesystem; fastest with many relations | shortest | `doc:` destructive once file transfer starts: a backup is the rollback; only an abort before the tool says the old cluster is unsafe is restartable |
| Logical replication to a new cluster | both clusters running; a primary key (or replica identity) on every replicated table; `wal_level = logical` on the old one | seconds at cutover | the old cluster stays complete until you stop writing to it: the best rollback story |

Choose by the downtime the owner accepts and the rollback the owner needs; a recent, restore-tested backup is a precondition of every row (a backup nobody restored is not one). The logical method does not replicate everything: `doc:` read the logical-replication chapter's restrictions for the target version (DDL, sequence values, large objects are the ones that matter for a cutover; not run here) and plan sequence values and schema changes by hand.

## Preconditions to check on the OLD cluster before the window

- `doc:` `pg_upgrade` refuses columns of the `reg*` types other than `regclass`, `regrole`, `regtype` (for example `regproc`, `regoper`, `regconfig`): find them first (`information_schema.columns` / `pg_attribute` with the type) and change the table. `pg_upgrade --check` finds what it cannot carry and changes nothing; the old and new servers must use different ports. Seen: `--check` printed "Clusters are compatible" for an 18.7 to 18.7 pair with an extension, extended statistics and a sequence.
- Installed extensions: each needs its shared library in the NEW installation; `doc:` do not run `CREATE EXTENSION` in the new cluster (the catalog comes from the old one). Seen: after the run the extension kept its OLD version (`pg_extension.extversion` of `pg_stat_statements` read 1.12), and the tool listed "Checking for extension updates"; `doc:` it writes a script for updates; run it after the upgrade. For Timescale the extension and the PostgreSQL major must be a pair the vendor supports: the module's `image.lock` states the tested pair, and a bump of one half alone is an outage vector.
- Locale and encoding, data checksums on or off, prepared transactions (none may exist), tablespace directories, the `postgresql.conf` and `pg_hba.conf` of the new cluster written by hand (they are not carried).
- Replication slots and standbys (`doc:`, the `pg_upgrade` page and the logical-replication upgrade chapter): the tool carries LOGICAL slots of a publisher, and the subscription state and origins of a subscriber, to the upgraded cluster ONLY when the OLD cluster is version 17.0 or later; on older clusters they are silently ignored. Preconditions: the new cluster has `wal_level = logical` and enough slots, the output plugins are installed, the old publisher has delivered everything and no slot is marked conflicting. PHYSICAL slots are never carried. Standbys are rebuilt, or synchronised from the upgraded primary by the documented `rsync` procedure (link mode only); on that path slots are not copied for an old primary before 17.0, and from 17.0 only logical ones: recreate the rest by hand.
- Size and time: run `--check` and a full rehearsal on a restored copy of production data with `--jobs` near the core count, and record the time. The pinned server proves the steps, not your duration.

## Statistics: what is carried and what must be rebuilt

`doc:` (release notes of the pinned major) carrying planner statistics through `pg_upgrade` is NEW in 18: the tool that ships with 18 does it, and an upgrade whose target is an older major carries none. Extended statistics (`CREATE STATISTICS`) are not carried even then. The tool has `--no-statistics` to skip it.

Seen (18.7 to 18.7, table with column statistics, an extended statistics object `(dependencies, ndistinct)`, an index, a sequence advanced to 5):
- Per-column planner statistics were CARRIED (`pg_stats`: 3 rows before and 3 after, no `ANALYZE` run).
- The DATA of the extended statistics object was NOT carried: the object exists in the catalog, `pg_stats_ext` had 0 rows in the new cluster. Its estimates are what they were before `CREATE STATISTICS` until it is analysed again.
- Cumulative counters were reset: `pg_stat_user_tables` showed `n_live_tup` 0 and `last_analyze` unset, so autovacuum's thresholds start from nothing and the first autoanalyze arrives late on a big table.
- The sequence kept its value (next was 6); the data files and indexes were intact.
- `pg_upgrade` printed the step to run next, and it worked: `vacuumdb --all --analyze-in-stages --missing-stats-only` (it built the missing extended-statistics rows and set `last_analyze`), then `vacuumdb --all --analyze-only`. `doc:` `--no-statistics` skips the transfer.

Dump and restore, seen with the same data: `pg_dump` with no statistics option wrote NO statistics (0 statistics calls) and the restored database had 0 `pg_stats` rows; `pg_dump --statistics` wrote 5 calls (2 relation, 3 attribute, 0 extended) and the restore had the 3 `pg_stats` rows but again 0 extended-statistics rows. So after ANY method: run an analyse pass, then check extended statistics exist:

```sql
SELECT s.stxrelid::regclass AS tbl, s.stxname, (SELECT count(*) FROM pg_stats_ext e WHERE e.statistics_name = s.stxname) AS data_rows
FROM pg_statistic_ext s ORDER BY 1, 2;
SELECT relname, n_live_tup, last_analyze, last_autoanalyze FROM pg_stat_user_tables ORDER BY n_live_tup DESC LIMIT 20;
```

An upgrade that goes live before this step serves the first minutes or hours on defaults: plans flip on correlated columns (`statistics-and-planner.md`). Put the analyse pass inside the maintenance window, in stages, and open traffic after the first stage.

## What to verify after

1. `SELECT version();` and the settings that matter against the old ones (`pg_settings` where `source` is not default); defaults can differ between majors.
2. Extensions and their versions (`pg_extension`), then the update script the tool wrote; Timescale's own post-upgrade step per its documentation.
3. The statistics block above; then the top statements by `total_exec_time` (`evidence-loop.md`) against the numbers captured BEFORE: compare plans of the top five with `EXPLAIN` on the same parameters, not just timings.
4. Row counts and a checksum of a few large tables against the old cluster (they are both still there); sequences against the old values.
5. Replication and slots rebuilt, monitoring and backups pointed at the new cluster, and a restore test of a backup taken after the upgrade.
6. Only then run the old cluster's deletion script the tool generated (`doc:` `delete_old_cluster`); keep the old cluster until the rollback window the owner agreed has passed.

## Rollback story, per method

Dump and restore, copy and clone: stop the new cluster, point clients back; writes made to the new cluster after cutover are lost unless you reverse-replicate, so state the cutover point. `--link` and `--swap`: after the new cluster accepted writes the old one is not a rollback, only the backup is. Logical replication: stop writes, repoint, and the old cluster is complete up to the cutover; to keep it current after cutover you must replicate back (not covered here). In every case say which writes a rollback loses.

## Not run here

A real cross-major `pg_upgrade` (only 18.7 to 18.7), a link or swap run, a large database, Timescale, a standby upgraded by `rsync`, logical replication cutover, and the target version's release-note incompatibilities. Report them under "Not validated".
