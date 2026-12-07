# Connecting to ClickHouse from an application

Use the native protocol over TLS (port 9440) with a driver that verifies the server certificate. Example DSN (Go driver shape):

```
clickhouse://app_rw:${CLICKHOUSE_APP_RW_PASSWORD}@clickhouse.internal:9440/app?secure=true&skip_verify=false&dial_timeout=5s&read_timeout=30s&max_execution_time=30
```

`secure=true` with `skip_verify=false` is mandatory: trust only your CA. The password comes from your secret store, never the repo.
Always set a dial timeout, a read timeout and `max_execution_time` (the profile caps them anyway).

## Inserts: batch on the client

Every INSERT creates at least one **part** on disk; background merges fold parts together. Many tiny inserts outrun the merges and end in
`TOO_MANY_PARTS` (inserts are delayed at 150 parts per partition and rejected at 300 here). Insert in blocks of tens of thousands of rows
(at least 1,000, ideally 10,000 to 100,000), one INSERT per block, from few connections. If the client cannot batch, use `async_insert=1`
with `wait_for_async_insert=1` (the `app_rw` profile sets both): the server buffers small inserts and flushes them as one part, and the
client is acknowledged only after the flush. `wait_for_async_insert=0` acknowledges before the data is durable: do not use it for data you
cannot lose. Client batching is preferred (no buffer to lose, predictable parts); async inserts are the fallback.

## Retries and idempotency

An insert that timed out may have landed. Retrying the same block is safe for plain `MergeTree` only if deduplication catches it:
`insert_deduplicate=1` (default for replicated tables, off for plain `MergeTree` unless `non_replicated_deduplication_window` is set)
deduplicates an identical block. Make blocks deterministic (same rows, same order) or carry an idempotency key and de-duplicate on read.

## Reads

Use the `app_ro` account (`readonly=1`: no writes, no setting changes). Bound every query: it is capped by `max_execution_time`,
`max_memory_usage` and `max_rows_to_read`; a `MEMORY_LIMIT_EXCEEDED` or `TIMEOUT_EXCEEDED` means narrow the query, not raise the cap.
Filter on the leading `ORDER BY` columns (`tenant_id`, `event_type`, time) or use the projection / skip index; read rollups from
`events_hourly` with `sum(...) GROUP BY`. Pass values as typed query parameters (`{tenant:UInt32}`), never by string concatenation.
