<!-- sql-parse -->
# Connections and pooling (PostgreSQL 14 to 18)

Cards: `online-schema-change` (restarts and cutovers), `load-parameters-and-scaling-path`. The module ships one server with no pooler and no replica: a pooler or replica proposal is a gap row (SKILL.md step 7).
A pool is a queue in front of a scarce resource (CPU and I/O of the server). Size it from measured concurrency, not from the number of application threads. Behaviour needing a given version says so.

## Why a connection is expensive

- One OS process per backend (`backend_type = 'client backend'`): fork at connect, its own caches of catalog entries and plans, private memory of a few MB when idle that grows with use. Memory of an active backend adds `work_mem` per sort or hash node (times parallel workers, times `hash_mem_multiplier` for hashes): 200 connections x 3 nodes x 64MB is a 38GB worst case, which is why `max_connections` is not "free".
- Connect cost: TCP, TLS, authentication, fork: a few ms for a local non-TLS connect; tens of ms once TLS, authentication and a remote network hop are involved. A client that connects per request spends more on connecting than on the query.
- Snapshot cost: every statement takes a snapshot that scans the proc array; a large number of IDLE connections made this expensive before PG 14, which removed most of that cost (snapshot scalability work). On 13 and older, many idle connections slow active ones; on 14+ they mostly cost memory and file descriptors. Verify on the target with the active-count measurement below, not from memory.
- More active backends than cores raises latency (context switching, lock and buffer contention) without raising throughput: throughput peaks near a modest multiple of cores and then falls.
- `max_connections` (default 100; `SHOW max_connections;`) is fixed at start, and `superuser_reserved_connections` (default 3) is carved out of it: raising it needs a restart, so a pool is the lever that does not.

## Evidence: what the connections are doing

```sql
-- as app_monitor: the shape of the load
SELECT state, wait_event_type, count(*), max(now() - state_change) AS longest_in_state
FROM pg_stat_activity WHERE backend_type = 'client backend' GROUP BY 1, 2 ORDER BY 3 DESC;
-- who holds idle-in-transaction sessions, and how long
SELECT pid, usename, application_name, client_addr, now() - xact_start AS xact_age, left(query, 80) AS last_query
FROM pg_stat_activity WHERE state IN ('idle in transaction', 'idle in transaction (aborted)') ORDER BY xact_start LIMIT 20;
-- headroom
SELECT count(*) AS used, current_setting('max_connections')::int AS max FROM pg_stat_activity WHERE backend_type = 'client backend';
```
- Sample these every few seconds for a few minutes at peak (a single sample lies). Read: `active` count (the real concurrency), `idle` (connections that exist for nothing), `idle in transaction` (a client holding a connection and its locks while doing something else: a defect, not a sizing question; it holds back vacuum only when it also holds an xid or snapshot, always under REPEATABLE READ/SERIALIZABLE, under READ COMMITTED only after a write: see `backend_xid`/`backend_xmin` in `pg_stat_activity`).
- Group by `application_name`/`usename`/`client_addr` to find which service holds what. Rejections show as `FATAL: sorry, too many clients already` or `remaining connection slots are reserved` in the server log.
- Throughput and service time: `pg_stat_statements` `calls`, `total_exec_time` over a window give queries per second and mean DB time per query, the two inputs to the sizing below.

## Sizing a pool

- Little's law: busy connections needed = arrival rate x time each query keeps a connection. Example: 2,000 queries/s at 5 ms of connection time each = 10 busy connections on average. Add headroom for bursts and variance (2x): a pool of about 20. Check it against the evidence: the observed `active` count at peak should be of that order; if the application shows 200 active, queries are slower than 5 ms under load (find why first: plan, locks) or connections are held outside the query.
- Connection time is more than DB time: a transaction that runs 5 ms of SQL but holds the connection 50 ms (the application does an HTTP call or computes between statements) needs 10x the pool. Measure `xact_age` and `idle in transaction` counts; fix by moving non-database work outside the transaction before enlarging anything.
- Upper bound: a common starting rule is a small multiple of the server's cores (for example 2 to 4 x vCPU for the total active across ALL pools, fewer on spinning disks or heavy I/O waits). It is a hypothesis: load-test and look for the knee where throughput stops rising and p95 starts to climb. Total across instances = pool size per instance x number of instances x number of pools; compute it against `max_connections` minus reserved and minus admin and replication connections.
- Small pools queue; that is the point. A wait for a free connection of a few ms is cheaper than 200 backends contending. Give the wait a bound (pool acquire timeout, below the request timeout) so overload fails fast instead of piling up.
- Verify: after the change, the `active` count stays at or below the pool total, p95 of the endpoint did not rise from queueing (pool wait metric), and no `too many clients` in the log. State what was not measured (burst shapes, failover).

## Client-side pool or a pooler

- Client-side pool (the driver or framework): free, one per process, so the total scales with instance count; idle connections multiply across instances (50 pods x 10 = 500). Fine for a few long-lived instances.
- External pooler (PgBouncer-class): many client connections multiplexed onto a small server pool; the cap on server connections holds regardless of fan-out. It adds a hop (sub-millisecond on the same host or network, more across zones) and a component to operate and to make highly available.
- Pooling modes in PgBouncer terms:
  - session: a server connection is held for the client's whole connection. No behaviour change, little multiplexing gain: only avoids connect cost.
  - transaction: the server connection is returned at transaction end. The usual choice for many clients. Breaks anything that relies on the connection between transactions (next list).
  - statement: returned after every statement; multi-statement transactions are not allowed. Rare.
- What breaks in transaction mode (each failure is visible as wrong behaviour on a different backend, not as an error):
  - Session state: `SET` (without `LOCAL`), `SET ROLE`, `SET search_path`, any other session `SET`. Use `SET LOCAL` inside the transaction, or role/database-level defaults (`ALTER ROLE ... SET`), or the pooler's per-pool parameter. PgBouncer re-applies only the parameters the server reports (such as `client_encoding`, `DateStyle`, `TimeZone`, `standard_conforming_strings`, `application_name`) and a configurable extra list (`track_extra_parameters`): verify the list for the installed version.
  - Session advisory locks (`pg_advisory_lock`): the lock stays on a backend the next transaction may not get, and a later unlock hits another backend. Use `pg_advisory_xact_lock`.
  - `LISTEN`/`NOTIFY`: the subscription lives on one backend. Use a dedicated direct (session) connection for listeners.
  - Temporary tables outside the creating transaction (`ON COMMIT DROP` within one transaction is fine); `WITH HOLD` cursors; `DECLARE CURSOR` across transactions; `PREPARE`/`DEALLOCATE` by name.
  - Prepared statements: protocol-level prepared statements (the extended protocol, used by most drivers by default) were unsupported in PgBouncer transaction mode until 1.21 (2023), which added `max_prepared_statements` to track them (in 1.21 it defaulted to 0, so it had to be set; later default: verify with `SHOW CONFIG`); below that, disable server-side prepare in the driver (for example `prepareThreshold=0` in the JDBC driver, `statement_cache_size=0` in asyncpg) or you get `prepared statement "..." does not exist`/`already exists`. Other poolers differ: verify the version and mode in its documentation.
    Generic plans: a driver that prepares and reuses statements hits the custom-vs-generic plan switch (see `statistics-and-planner.md`).
  - Session-level `statement_timeout` and `idle_in_transaction_session_timeout` set per role are fine; set via `SET` they leak or vanish across clients.
- Probe a pooler before trusting it: run the application's real driver against it in the target mode with the integration suite plus one test per feature above that the code uses (grep the codebase for `LISTEN`, `pg_advisory_lock`, `SET `, `CREATE TEMP`, `WITH HOLD`, `DECLARE`), and migration tools (many take session advisory locks: run them on a direct connection). A grep and a test run do not prove absence of session state (dynamic SQL, ORMs, extensions); say what was not proven.

## Timeouts that must agree

Keep each outer layer longer than the one inside it, except where the outer one is meant to cut first. Mismatches and what they produce:
| Mismatch | Failure seen |
|---|---|
| Load balancer or NAT idle timeout (often 60 s to 350 s; check the platform's value) shorter than the pool's idle time | first query after quiet period fails with "connection reset" or hangs until TCP timeout |
| Client pool `maxLifetime`/idle time longer than the pooler's `client_idle_timeout` (default off: verify) or than a server-side kill | pool hands out a connection the other side already closed. (`server_lifetime` only closes unused pooler-to-server connections, never a client's) |
| Client pool max lifetime not a few percent below the shortest outer limit | all connections expire together and reconnect in a storm; add jitter |
| TCP keepalive left at the OS default (idle 2 h on Linux when `tcp_keepalives_idle` = 0) | dead peers (failover, NAT drop) are detected after hours; set `tcp_keepalives_idle`/`interval`/`count` below the LB timeout, or driver keepalive |
| Application timeout shorter than `statement_timeout` | client gives up, the server keeps running the query, work piles up; cancel on timeout (driver cancel) or set `statement_timeout` just under it |
| `idle_in_transaction_session_timeout` shorter than the application's longest legitimate transaction pause | `FATAL: terminating connection due to idle-in-transaction timeout`; fix the code, not the number (module values per role are in `locks-vacuum-bloat.md`) |
| Pooler `query_wait_timeout` (PgBouncer default 120 s; verify) far above the request timeout | clients wait for a pool slot long after the caller left |
| Connect timeout unset or very long | an instance blackholed at failover stalls every new request; set it in seconds |
`idle_session_timeout` (PG 14+) closes sessions idle outside a transaction; `transaction_timeout` (PG 17+) bounds a whole transaction; both default to 0 (off): `SHOW` them.

## Pool exhaustion: who holds, for how long, why

1. Confirm: pool metric `waiting`/`pending` above 0, pooler `cl_waiting` above 0 or errors "timeout waiting for connection", while server `active` is low (a holding problem) or high (a database slowness problem).
2. Who holds: the idle-in-transaction query above, and for the client pool the leak-detection setting of the driver (it logs the stack of a connection held longer than N seconds).
3. Why: (a) leaked connection (a path that never closes: error branches); (b) transaction spanning non-database work; (c) slow queries holding connections (go to the plan: `plan-reading.md`); (d) lock waits stacking up (`locks-vacuum-bloat.md`); (e) pool too small for measured concurrency; (f) retry storm after a failure that multiplies load.
4. Fix ladder, cheapest and most reversible first: close the leak or shorten the transaction; add the statement and acquire timeouts so overload fails fast; fix the slow query or lock; cap retries with backoff and jitter; only then enlarge the pool, within the server budget computed above; then a pooler in transaction mode for fan-out; raise `max_connections` last (memory, restart).
5. Verify: wait metric returns to near zero under the same load, `idle in transaction` count at peak is zero or bounded by the timeout, no regression of the server's `active` count.

## Replicas, failover, DNS

- A pool keeps connections to an address; after a failover, connections to the old primary may still be alive (and read-only or dead). Either the pool validates on borrow (cost: a round trip) or it runs with short max lifetime, or the pooler/proxy is reconfigured by the failover tool. Test it: kill the primary during a load test and time the recovery.
- DNS: a pool resolves at connect; a long-lived connection never sees a changed record. A TTL change helps only new connections: combine with max lifetime. JVM and other runtimes may cache DNS beyond the TTL (verify the setting).
- libpq/most drivers: `host=a,b` with `target_session_attrs=read-write` (`any` and `read-write` predate PG 14; PG 14 added `read-only`, `primary`, `standby`, `prefer-standby`) selects by role at connect; `load_balance_hosts=random` (PG 16+) spreads across hosts. A connection chosen as primary stays on a demoted node until it errors: still validate.
- Read/write split: separate pools per target so a slow report cannot starve OLTP; size each from its own evidence. Replica lag makes read-your-writes fail: route those reads to the primary (`pg_stat_replication`, `replay_lag`). Whether to add a replica at all: prod-architect.

## Serverless and many-instance fan-out

Each function instance or pod opens its own pool: N instances x pool size can exceed `max_connections` during a scale-out, and cold starts reconnect together. Use a pooler in transaction mode (or a managed proxy) in front, a pool size of 1 to 2 per function instance, and cap concurrency of the function. Evidence: connection count over time against deployment events; `too many clients` at scale-out. Do not paper over it by raising `max_connections`.

## What to monitor

- Server: `used / max_connections`; `active` count; `idle in transaction` count and oldest `xact_age`; connection rate (connects per second from logs with `log_connections` if enabled: it is not on by default); wait events of type `Client`/`LockManager` growing.
- PgBouncer-class (admin console): `SHOW POOLS;` (`cl_active`, `cl_waiting`, `sv_active`, `sv_idle`, `maxwait`: `maxwait` is in seconds and above 0 means clients are queueing now; `maxwait_us` is the microsecond part, needed for sub-second alerting), `SHOW STATS;` (`avg_wait_time`, `avg_query_time`, `avg_xact_time` per interval), `SHOW CLIENTS;` and `SHOW SERVERS;` (who holds, state, age), `SHOW CONFIG;`. Alert on sustained `cl_waiting` and on `maxwait`/`maxwait_us` over a few hundred ms; saturation is `sv_active` at the pool size.
- Client pool: active, idle, pending, acquire time, timeouts, leak warnings.

## MongoDB

Drivers keep a pool per client per server (`maxPoolSize`, `minPoolSize`, `maxIdleTimeMS`, `waitQueueTimeoutMS`; defaults differ per driver and version: verify). One client object per process, never per request; connection storms from many app instances are the same fan-out problem. See `mongo.md`.

Not covered: choosing a managed proxy product, replica topology (prod-architect).
