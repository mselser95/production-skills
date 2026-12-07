# Client contract

- Connect over HTTPS only and VERIFY the server certificate against your CA (`ca_certs`, never `verify=false`). Hostname must match the certificate (`opensearch`, `localhost`, `127.0.0.1` in dev).
- Credentials: the `app_rw` user for writers, `app_ro` for readers, from a secret file or the secret store, never in the URL, argv or the environment of a shared process.
- Timeouts on every call: connect 3 s, request 10 s (search) and 30 s (bulk). A request without a timeout is a bug.
- HTTP 429 (`es_rejected_execution_exception`, circuit breaker) and 503: retry with exponential backoff and jitter, a bounded number of times; bulk responses can be `200` with per-item errors, so read `errors` and retry only the failed items. HTTP 400/403 are not retried.
- Write through the alias `app-orders` (the write alias): never to a backing index name. Documents have an explicit `_id` (the business key `order_no`), so a retried write is idempotent.
- Pagination: `size` <= 100 and `search_after` with a point in time (`POST /app-orders/_search/point_in_time?keep_alive=1m`); `from` beyond 0 and `size` beyond 100 are refused by the gate and by `index.max_result_window`. Never `scroll` for user-facing paging.
- Queries: no leading wildcard, no scripts, no `query_string` from user input, no `match_all`; filters (`term`/`range`) go in `bool.filter`, text relevance in `must`.
- The index is eventually visible (5 s refresh) and is not the system of record: read-your-writes needs the source of truth, or a GET by id.
