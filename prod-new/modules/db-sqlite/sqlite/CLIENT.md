# Client contract

SQLite keeps most settings per connection. A service that opens a connection and skips this file runs with foreign keys
off, the driver's default wait on a locked database (the C library waits 0 ms; Python's `sqlite3.connect` passes `timeout=5.0`, i.e. 5 s; other drivers differ) and the rollback journal. Apply `pragmas.sql` on EVERY connection, right after open and before
any statement, in the file's order: `busy_timeout` is first on purpose, because even `PRAGMA journal_mode` can fail with SQLITE_BUSY on a contended open if no wait is set (the live demo hit exactly this) (the check reads that file; a connection pool needs it in its on-connect hook, not once at startup).

## The pragmas

### journal_mode
`WAL`. Readers and the single writer stop blocking each other. It is stored in the file, so it survives reconnects, but set it
anyway: a freshly created file starts in the rollback mode. WAL needs a local filesystem (never a network mount).

### synchronous
`NORMAL`. In WAL mode a commit is not synced to disk each time; a power loss or OS crash can roll back the most recent commits,
though the database stays consistent. Use `FULL` for a ledger where a confirmed commit must survive power loss; an application crash
alone loses nothing with either setting.

### foreign_keys
`ON`. It is OFF by default and is a per-connection setting, so one connection that forgets it can insert orphans. It cannot
be changed inside a transaction.

### busy_timeout
`5000` ms. How long a statement waits for a lock before it returns SQLITE_BUSY. The C library's default is 0 (the first contention fails at once); Python's `sqlite3.connect(timeout=5.0)` sets 5 s by itself, so state
the value explicitly rather than relying on a driver default, and note that `PRAGMA busy_timeout` replaces the driver's setting. Pick a value above your longest legitimate write transaction (this contract assumes writes under
a second) and below your request timeout; 5 s covers a checkpoint or a short batch without hiding a stuck writer for long.

### temp_store
`MEMORY`. Sorts, temp tables and indexes for `ORDER BY` / `GROUP BY` stay in RAM instead of temp files. Bounded by the
query; if you sort very large results, measure memory.

### cache_size
`-20000`. A negative number is a size in KiB (about 20 MB per connection), a positive one is pages. The default is small;
a larger page cache keeps hot index pages in memory. It is per connection: size it times the pool.

### mmap_size
`268435456` (256 MiB). Reads of the database file through memory mapping instead of read calls; helps read-heavy workloads.
It is a ceiling, not an allocation. A disk fault on a mapped region can crash the process rather than return an error: set `0`
if that trade is wrong for you.

### wal_autocheckpoint
`1000` pages (the default, stated so it is a decision). The connection that commits past this size runs a passive checkpoint.
A reader that never ends prevents checkpoints and the WAL grows (alert `SqliteWalGrowing`).

### journal_size_limit
`67108864` (64 MiB). After a checkpoint the WAL file is truncated down to this size instead of staying at its high-water mark,
so a one-off bulk load does not hold disk forever.

### trusted_schema
`OFF`. A database file is input: with this off, an application-defined SQL function used inside a view, a trigger or a schema
structure (CHECK, DEFAULT, generated column, index expression) is refused unless it was registered with `SQLITE_INNOCUOUS`
(and without `SQLITE_DIRECTONLY`); built-in functions the library marks safe keep working. So: do not call your own functions from
schema objects, or register them innocuous, which a driver may not let you do; keep side-effecting functions `SQLITE_DIRECTONLY`.
Turn it off on every connection; the SQLite security notes recommend it for applications with custom functions.

### secure_delete
`FAST`. Deleted content is overwritten with zeros only where that costs no extra I/O. `ON` overwrites everything (slower
deletes, use it for data that must not linger in free pages or the WAL); `OFF` is fastest. The choice here is a middle one.

## Transactions

- **Write with `BEGIN IMMEDIATE`.** A deferred transaction that starts with a read and then writes must upgrade its snapshot to
  the write lock. If another connection committed in between, the upgrade fails at once with SQLITE_BUSY (in WAL mode,
  SQLITE_BUSY_SNAPSHOT), and `busy_timeout` does not help because waiting cannot make the stale snapshot current. `BEGIN
  IMMEDIATE` takes the write lock first, so contention shows up as a wait (which `busy_timeout` covers) at the top. The
  live demo reproduces both outcomes.
- **One write connection, a pool of read connections.** Funnel every write through one connection (a queue or a mutex
  in the process); readers use their own connections. Open read-only connections with `mode=ro` or `PRAGMA query_only = ON`.
- Keep write transactions short: no network call, no user wait, inside one.
- **SQLITE_BUSY** (another connection holds the lock, after `busy_timeout`): retry the whole transaction a bounded number of times
  with jitter, then fail the request and increment `app_sqlite_busy_errors_total`. Never retry a single statement inside a
  transaction. **SQLITE_LOCKED** (a conflict inside one process, e.g. a shared cache or a statement still open on the same
  connection): it is a code bug to fix, not to retry blindly; count it in `app_sqlite_locked_errors_total`.
- Finish every statement and cursor; an open read statement pins a snapshot and blocks checkpoints.

## Schema rules

- `STRICT` on every table: columns refuse values of the wrong type instead of storing them (check rule `STRICT`).
- `NOT NULL` unless null has a meaning; `CHECK` for ranges and enums; every foreign key has an explicit `ON DELETE` and an index on the
  child column (check rule `FK`).
- `INTEGER PRIMARY KEY` is the rowid alias: free, and the fastest lookup. Use `WITHOUT ROWID` only when the primary key is a
  non-integer or composite key and rows are small, which saves the second b-tree; do not use it for wide rows.
- **No floats for money.** Store integer minor units plus a currency code (check rule `MONEY`).
- **Time is an integer: Unix epoch seconds, UTC**, in columns ending `_at` (check rule `TIME`). One representation means one
  comparison and one index order; text dates invite mixed formats.
- Run `PRAGMA optimize` before a short-lived connection closes. A long-lived service runs `PRAGMA optimize=0x10002` once at
  open (3.46.0+) and `PRAGMA optimize` about daily. After a bulk load or index creation run `ANALYZE` once so the planner
  has statistics.

## Example (Python)

```python
conn = sqlite3.connect(path, isolation_level=None)   # you issue BEGIN yourself
for line in open("pragmas.sql"):                      # or inline the same statements
    stmt = line.split("--")[0].strip()
    if stmt:
        conn.execute(stmt)
conn.execute("BEGIN IMMEDIATE")
# ... writes ...
conn.execute("COMMIT")
```
