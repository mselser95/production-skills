# How a service connects

Account: `app_rw` (service), `app_ro` (reports). Never `app_migrator` at runtime, never root. Password from a secret
file or your secret manager, never in the image or the repo.

DSN (Go driver syntax; the shape is the same in every driver: TLS verified, three timeouts, UTC, utf8mb4):

```
app_rw:${APP_RW_PASSWORD}@tcp(mysql:3306)/app?tls=mysql-ca&timeout=3s&readTimeout=5s&writeTimeout=5s&parseTime=true&loc=UTC&charset=utf8mb4&collation=utf8mb4_unicode_ci
```
`tls=mysql-ca` names a TLS config you register in code from the CA file (`mysql_ca`) with the server name `mysql`.
The server refuses a connection without TLS (`require_secure_transport`), so a client with `tls=false` fails fast.

## Pool sizing
Total connections of all instances must stay under `max_connections` (100) minus a reserve of 10 for operators and the
exporter: `max_open_per_instance = floor(90 / instances)`. Set `max_idle` equal to `max_open`, a connection lifetime of 5 to 10
minutes (below `wait_timeout` = 600 s), and never let a request wait on the pool longer than its own deadline.

## Timeouts
Connect 3 s, read and write 5 s, per-request context deadline above them. A query that needs more is a batch job with its
own account and limits, not a reason to raise these.

## Retries
Retry only a whole transaction, only when it is idempotent, with jittered backoff and a small cap (3 tries). Three errors say "try again":
- **1213** deadlock: the server already rolled the whole transaction back.
- **1205** lock wait timeout (`innodb_lock_wait_timeout` = 10 s): with `innodb_rollback_on_timeout = OFF` (the server's value, read live) ONLY THE
  STATEMENT was rolled back and the transaction is still open holding its locks. Issue `ROLLBACK` first, then retry the whole transaction.
- **1020** "record has changed since last read": on this MariaDB line `innodb_snapshot_isolation = ON` (default since 11.6.2, read live), so a
  locking statement that would touch a row changed after your snapshot fails instead of silently reading a newer version. Roll back and retry the whole transaction.
Everything else (constraint 1062/1452/4025, syntax, access denied) is a bug or an answer: do not retry. A connection error in the middle of a COMMIT is
unknown: re-read before repeating.

## Isolation
The default is REPEATABLE READ (set explicitly in the server config). Consequences: a locking read or write by a range (`WHERE created_at > ...`,
`FOR UPDATE` on a non-unique index) takes gap locks, so two transactions inserting into the same range can block or deadlock even without touching the
same row; and with snapshot isolation on, writing a row someone else committed after your first read fails with 1020 (above). Keep transactions short, lock
by unique key where you can, touch rows in one fixed order, and use READ COMMITTED for a session only when you accept non-repeatable reads.

## Queues
Claim work without blocking other workers:
```
START TRANSACTION;
SELECT id FROM orders WHERE status = 'pending' ORDER BY created_at LIMIT 10 FOR UPDATE SKIP LOCKED;
-- update the claimed rows, then COMMIT
```
It uses `idx_orders_status_created`; rows locked by another worker are skipped instead of waited for.
