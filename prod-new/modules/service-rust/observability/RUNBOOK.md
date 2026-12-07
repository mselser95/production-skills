# service-rust runbook

Alerts link to the headings below (`RUNBOOK.md#<heading>`). The rules are in `alerts/service.rules.yml`, tested by
`alerts/service.rules.test.yml`. Series and labels are defined by `emitted-metrics.yaml`. Scrape with
`curl -s HOST:PORT/metrics | grep '^svc_'`. The store of this module is IN MEMORY (`src/main.rs:52`): a restart empties the
ledger and resets every counter. A generated service with a durable store changes the mitigations below (a restart
then loses nothing, and repairing the store becomes possible); read them with that in mind.

## SvcHttp5xxRatioHigh

More than 5% of HTTP replies of one scrape job over 5 minutes were 5xx, at more than 0.1 replies/s
(`svc_http_requests_total{code="5xx"}`). The `code` label is a class, and every status outside 2xx and 4xx lands in `5xx`.

1. Find the route: `sum by (route) (rate(svc_http_requests_total{code="5xx"}[5m]))`. `healthz` or `metrics` points at the
   process, `deposit` or `withdraw` at the ledger (a 500 is a store error or an invariant violation, `adapter/src/http.rs:720-722`).
2. Read the service log for the same window (`svc_build_info` shows the running `revision`).
3. Check `svc_units_conserved_violations_total`: a violation answers 500 and applies nothing.
4. Mitigation: roll back to the previous `revision` if the 5xx began with a deploy. A restart of this in-memory service
   empties the ledger, so capture `/metrics` and the log first and restart only for a hung process.

## SvcEventsRejectedRatioHigh

More than half of the ledger commands of one scrape job, over 10 minutes, ended `outcome="rejected"` (`svc_events_total`),
at more than 0.1 commands/s. The code counts EVERY failed command as `rejected` (`app/src/ledger.rs:116-119`): a domain
refusal, but also a store error or an invariant violation. The outcome label cannot tell them apart.

1. Tell the causes apart by the HTTP reply, which the service does expose: `sum by (route, code) (rate(svc_http_requests_total[10m]))`.
   `4xx` on `deposit` or `withdraw` is a domain refusal or bad input (409 insufficient funds or reused id, 422 overflow, 400 invalid;
   `adapter/src/http.rs:710-719`); `5xx` is a store error or an invariant violation (500, `:720`).
2. If `svc_units_conserved_violations_total` rose, handle it as SvcUnitsConservedViolation instead.
3. Spans `svc.deposit` / `svc.withdraw` (attribute `event_type`, `observability/spans.yaml`) are closed as errors for every
   failed command, so a trace backend shows the failing stage.
4. Mitigation: none on the service for 4xx; fix or throttle the caller, or fund the account (compare `svc_balance_units`).
   Raise the threshold if the workload legitimately sits near zero balance.

## SvcUnitsConservedViolation

`svc_units_conserved_violations_total` is above 0: before applying a command the ledger found the stored state
breaking the conservation of units, refused the command and applied nothing. This is the one alert that means a corrupt state, not load.

1. Capture the evidence BEFORE any restart: `curl -s HOST:PORT/metrics`, the service log, `GET /balance`
   (`svc_balance_units`), and `svc_last_applied_unix_seconds` for the last applied write.
2. Stop writers to this instance.
3. Mitigation: the store is in memory, so there is nothing to repair in place and a restart discards the whole ledger
   state and resets the counter to 0 (which resolves the alert). Restart only once the evidence is captured and the
   loss is accepted. Find the cause in the code path that produced the state. A generated service with a durable
   store must instead repair or restore the store from the last good state first, then restart.

## SvcTelemetryErrors

`increase(svc_telemetry_errors_total[10m]) > 0`: a telemetry call was dropped, either with a wrong number of label
values or because a series cap was hit. Must stay 0.

1. This is a code bug, not load. Find which family is misused: the typed table in `crates/app/src/telemetry.rs`
   fixes names and label keys, so look at recent changes to callers passing label values.
2. Check for label-value growth (a high-cardinality value reaching the series cap).
3. Mitigation: fix the caller and deploy. The dropped samples are lost; other metrics stay trustworthy but may undercount.

## SvcHttpHeadEvictions

The rate of `svc_http_head_evictions_total` is above 0 for 10 minutes: the registry of connections still reading
their request head is full (48 entries, hard-coded in `adapter/src/http.rs:75`, not configurable), and the OLDEST
head is closed with no reply to admit a newcomer (`http.rs:344-350`).

1. Look for a slow-client flood: many connections from few sources, or an upstream proxy that holds sockets open.
   Compare with `rate(svc_http_requests_total[5m])`: real traffic dropping while evictions rise means clients are being starved.
2. The only knob is the head deadline `SVC_HEAD_DEADLINE_MS` (default 2000, 100 to 60000, must not exceed
   `SVC_REQUEST_DEADLINE_MS`; `platform/src/config.rs:144-148`). Lowering it frees slots sooner.
3. Mitigation: block or rate-limit the offending source at the edge, lower `SVC_HEAD_DEADLINE_MS`; the registry size needs a code change.

## SvcMetricsAbsent

`absent(svc_build_info)` for 5 minutes: no scraped sample of the build-info gauge from ANY instance. It is
fleet-wide: with several instances scraped, one dead instance does NOT fire it. It detects "no instance exports
metrics"; per-instance liveness is the scraper's own `up == 0`. The service sets the gauge at start (`src/main.rs:46`), so
absence means every target is down, unreachable or mis-configured, not "idle". The name is kept because it matches that
claim. The scrape line itself is asserted in `tests/process.rs`.

1. Is the process running? Check the orchestrator and the log for a start error (the service refuses to start
   without `SVC_AUTH_TOKEN`).
2. `curl -s HOST:PORT/metrics` from the scraper's network; check the scrape job target, port and network policy.
3. While this fires every other alert here is blind. Mitigation: restore the process (it starts with an empty ledger) or fix the scrape config.
