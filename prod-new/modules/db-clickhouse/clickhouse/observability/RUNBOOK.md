# ClickHouse runbook

Alert names are headings below (lower-case, no spaces). Query the server as `monitor` or `ch_admin`
(`bash bootstrap/dc.sh run --rm --entrypoint bash bootstrap /bootstrap/sql.sh ch_admin -q '...'`).

## Insert batching (read this first)

Most incidents here are "too many parts". Each INSERT makes a part; merges fold parts. Batch on the client (10,000 to 100,000 rows per
INSERT, a few per second at most per table). `async_insert=1` with `wait_for_async_insert=1` is the fallback when clients cannot batch:
the server groups small inserts into one part. Compare `async_insert` (server buffer, one more moving part, safe only with wait=1) with
client batching (no buffer, you own the retry).

## clickhousedown

Scrape of the built-in endpoint failed. `docker compose ps`, then the server logs (`docker compose logs clickhouse`). A restart takes
seconds to a minute (parts are loaded). If it restarts in a loop: `MEMORY_LIMIT_EXCEEDED` at startup or a broken part (see clickhousetablereadonly).

## clickhousetoomanyparts

`SELECT partition, count() FROM system.parts WHERE active AND table = 'events' GROUP BY partition ORDER BY count() DESC`. More than 120 in a
partition: inserts are too small (fix the client), or merges are behind (see clickhousemergessaturated), or the partition key is too fine
(a partition per day on a small table). `OPTIMIZE TABLE ... FINAL` is a last resort: it rewrites the whole table. Inserts slow at 150 and fail at 300.

## clickhouseinsertsdelayed

The server is deliberately slowing inserts (`parts_to_delay_insert`). Same fix as clickhousetoomanyparts: bigger batches. Check
`SELECT * FROM system.part_log WHERE event_type = 'NewPart' ORDER BY event_time DESC LIMIT 20`: tiny `rows` is the cause.

## clickhouseinsertsrejected

`TOO_MANY_PARTS` reached clients. Stop the small-insert source, wait for merges to drain (`SELECT * FROM system.merges`), then resume with
batching. Do not raise `parts_to_throw_insert`: it hides the problem and slows every query.

## clickhousemergessaturated

All merge slots busy for 15 minutes. `SELECT * FROM system.merges` and `system.mutations WHERE NOT is_done`: a huge mutation (ALTER UPDATE/DELETE) or
a merge on a very wide table holds the pool. Check disk (clickhousedisklow) and CPU limits. Replication queue (replicated tables only):
`SELECT * FROM system.replication_queue WHERE last_exception != ''`; none on this single node.

## clickhousememorylimitexceeded

A query hit `max_memory_usage` (the profile caps are in `bootstrap/10-roles.sql`) or the server hit its memory ratio. Find it:
`SELECT query, memory_usage, exception FROM system.query_log WHERE exception_code = 241 ORDER BY event_time DESC LIMIT 10`. Fix the query (filter earlier,
fewer GROUP BY keys, read a rollup); raise a cap only with evidence. A GROUP BY over a high-cardinality key is the usual cause.

## clickhousedisklow

Merges need free space of about the largest part; below that, inserts and merges fail. Free space: lower the TTL, drop old partitions as
`ch_admin` (`ALTER TABLE app.events DROP PARTITION '202601'`), or grow the volume. Disk use by table: `SELECT table, formatReadableSize(sum(bytes_on_disk)) FROM system.parts WHERE active GROUP BY table`.

## clickhousetablereadonly

A replicated table lost its Keeper session or metadata and went read-only (not possible on this single node; broken local parts show as
detached: `SELECT * FROM system.detached_parts`). With replication: check Keeper health first, then `SYSTEM RESTART REPLICA db.table`.

## clickhousebackupstale

No `BACKUP_CREATED` row in 26 hours. The value is also 0 after a server restart (`system.backups` lives in memory): run a backup, which is
the fix. `bash bootstrap/dc.sh --profile backup run --rm backup NAME`; read failures in `SELECT name, status, error FROM system.backups`.

## clickhousebackupfailed

A backup failed within the hour: `SELECT name, error FROM system.backups WHERE status = 'BACKUP_FAILED'`. Usual causes: the backup disk is full or not
writable by uid 101, or the account lacks `BACKUP`/`WRITE ON DISK`.

## clickhousecollectordown

Prometheus cannot read `/metrics/backup` over HTTPS: certificate expired (dev certs last 30 days), the `monitor` password changed, or the
handler is missing from `config.d/10-hardening.xml`. Until fixed, the backup alerts cannot fire.

## Slow inserts and slow queries

Slow inserts: see clickhouseinsertsdelayed. Slow queries: `EXPLAIN indexes = 1 <query>` and `EXPLAIN ESTIMATE <query>`; if `Granules` selected equals
initial, the filter does not match the `ORDER BY` prefix, a projection or a skip index.
